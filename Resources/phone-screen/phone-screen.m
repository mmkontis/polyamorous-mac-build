// phone-screen: the screen of an iPhone simulator as video, and taps and keys back to it (PhoneLive.swift).
//
//   phone-screen UDID [most pixels high]
//
// Out: H.264 in Annex B, as Android's own `screenrecord --output-format=h264 -` gives it, a frame whenever the screen changes. A delimiter
// follows each frame, so that the reader knows at once that it is whole. In, a line each, places from 0 to 1 of the screen:
//   d X Y [edge]   finger down (edge: 1 left, 2 top, 3 bottom, 4 right: the swipe begins outside the screen, as the one to the home screen does)
//   m X Y [edge]   moved
//   u X Y [edge]   up
//   k USAGE 1|0    a key of a keyboard (its HID usage) down or up
//   b home|lock    a button
// It ends when its input ends, so nothing is left behind when the app goes.
//
// Apple has no public way to see a simulator without the Simulator app's window. This is what that app itself uses (CoreSimulator, SimulatorKit),
// looked up by name, in a program of its own: when a new Xcode changes it, this program says so and ends, and the app takes pictures instead.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOSurface/IOSurface.h>
#import <VideoToolbox/VideoToolbox.h>
#import <dlfcn.h>
#import <objc/message.h>

static void say(NSString *s) { fprintf(stderr, "%s\n", s.UTF8String); fflush(stderr); }
static void fail(NSString *s) { say([@"error: " stringByAppendingString:s]); exit(2); }

@protocol SimContext <NSObject>
+ (id)sharedServiceContextForDeveloperDir:(NSString *)dir error:(NSError **)e;
- (id)defaultDeviceSetWithError:(NSError **)e;
- (NSDictionary *)devicesByUDID;
- (id)io;
- (NSUInteger)state;
- (NSArray *)ioPorts;
- (id)descriptor;
- (unsigned short)displayClass;
- (id)framebufferSurface;
- (void)registerCallbackWithUUID:(NSUUID *)u ioSurfacesChangeCallback:(id)b;
- (void)registerCallbackWithUUID:(NSUUID *)u damageRectanglesCallback:(id)b;
- (id)initWithDevice:(id)d error:(NSError **)e;
- (void)sendWithMessage:(void *)m freeWhenDone:(BOOL)f completionQueue:(dispatch_queue_t)q completion:(id)c;
@end

typedef void *(*MouseMessage)(CGPoint *, CGPoint *, uint32_t, NSUInteger, NSUInteger, CGSize);
typedef void *(*KeyMessage)(uint32_t, uint32_t);
typedef void *(*ButtonMessage)(uint32_t, uint32_t, uint32_t);

static id<SimContext> gDescriptor, gHID;
static dispatch_queue_t gWork, gOut;
static VTCompressionSessionRef gEncoder;
static VTPixelTransferSessionRef gTransfer;
static CVPixelBufferPoolRef gPool;
static int32_t gWide, gHigh, gMost = 1600;
static BOOL gDirty, gWaiting;
static double gLast;
static int64_t gFrame;

static double now(void) { return CFAbsoluteTimeGetCurrent(); }

static void put(const void *bytes, size_t n) {
    const uint8_t *p = bytes;
    while (n > 0) {
        ssize_t w = write(STDOUT_FILENO, p, n);
        if (w < 0) { if (errno == EINTR) continue; exit(0); }
        p += w; n -= (size_t)w;
    }
}

static void encoded(void *ctx, void *frame, OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
    if (status != noErr || !sample || !CMSampleBufferDataIsReady(sample)) return;
    static const uint8_t start[4] = {0, 0, 0, 1}, whole[6] = {0, 0, 0, 1, 9, 0xF0};
    NSMutableData *d = [NSMutableData data];
    NSArray *about = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    if (![about.firstObject[(__bridge id)kCMSampleAttachmentKey_NotSync] boolValue]) {
        CMFormatDescriptionRef f = CMSampleBufferGetFormatDescription(sample);
        size_t sets = 0;
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, 0, NULL, NULL, &sets, NULL);
        for (size_t i = 0; i < sets; i++) {
            const uint8_t *p; size_t n;
            if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, i, &p, &n, NULL, NULL) == noErr) { [d appendBytes:start length:4]; [d appendBytes:p length:n]; }
        }
    }
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    size_t length = CMBlockBufferGetDataLength(block), at = 0;
    NSMutableData *raw = [NSMutableData dataWithLength:length];
    if (CMBlockBufferCopyDataBytes(block, 0, length, raw.mutableBytes) != noErr) return;
    const uint8_t *b = raw.bytes;
    while (at + 4 <= length) {
        size_t n = ((size_t)b[at] << 24) | ((size_t)b[at + 1] << 16) | ((size_t)b[at + 2] << 8) | b[at + 3];
        if (at + 4 + n > length) break;
        [d appendBytes:start length:4];
        [d appendBytes:b + at + 4 length:n];
        at += 4 + n;
    }
    [d appendBytes:whole length:6];
    dispatch_sync(gOut, ^{ put(d.bytes, d.length); });
}

static void set(CFStringRef key, CFTypeRef value) { VTSessionSetProperty(gEncoder, key, value); }

// The encoder for a screen of this size, smaller when it is higher than is asked for.
static BOOL ready(int32_t w, int32_t h) {
    double k = h > gMost ? (double)gMost / h : 1;
    int32_t tw = (int32_t)(w * k / 2 + 0.5) * 2, th = (int32_t)(h * k / 2 + 0.5) * 2;
    if (gEncoder && tw == gWide && th == gHigh) return YES;
    if (gEncoder) { VTCompressionSessionInvalidate(gEncoder); CFRelease(gEncoder); gEncoder = NULL; }
    if (gPool) { CVPixelBufferPoolRelease(gPool); gPool = NULL; }
    gWide = tw; gHigh = th;
    NSDictionary *buffers = @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), (id)kCVPixelBufferWidthKey: @(tw),
                              (id)kCVPixelBufferHeightKey: @(th), (id)kCVPixelBufferIOSurfacePropertiesKey: @{}};
    if (CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)buffers, &gPool) != noErr) return NO;
    if (!gTransfer) VTPixelTransferSessionCreate(NULL, &gTransfer);
    if (VTCompressionSessionCreate(NULL, tw, th, kCMVideoCodecType_H264, NULL, NULL, NULL, encoded, NULL, &gEncoder) != noErr) return NO;
    set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
    set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
    set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel);
    set(kVTCompressionPropertyKey_MaxFrameDelayCount, (__bridge CFTypeRef)@0);
    set(kVTCompressionPropertyKey_MaxKeyFrameInterval, (__bridge CFTypeRef)@600);
    set(kVTCompressionPropertyKey_ExpectedFrameRate, (__bridge CFTypeRef)@60);
    set(kVTCompressionPropertyKey_AverageBitRate, (__bridge CFTypeRef)@14000000);
    set(kVTCompressionPropertyKey_ColorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2);
    set(kVTCompressionPropertyKey_TransferFunction, kCMFormatDescriptionTransferFunction_ITU_R_709_2);
    set(kVTCompressionPropertyKey_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2);
    say([NSString stringWithFormat:@"size %d %d", tw, th]);
    return YES;
}

static void draw(void) {
    gWaiting = NO;
    if (!gDirty) return;
    gDirty = NO;
    gLast = now();
    IOSurfaceRef s = (__bridge IOSurfaceRef)[gDescriptor framebufferSurface];
    if (!s) return;
    CVPixelBufferRef from = NULL, to = NULL;
    if (ready((int32_t)IOSurfaceGetWidth(s), (int32_t)IOSurfaceGetHeight(s)) && CVPixelBufferCreateWithIOSurface(NULL, s, NULL, &from) == noErr
        && CVPixelBufferPoolCreatePixelBuffer(NULL, gPool, &to) == noErr && VTPixelTransferSessionTransferImage(gTransfer, from, to) == noErr)
        VTCompressionSessionEncodeFrame(gEncoder, to, CMTimeMake(gFrame++, 60), kCMTimeInvalid, NULL, NULL, NULL);
    if (from) CVPixelBufferRelease(from);
    if (to) CVPixelBufferRelease(to);
}

// Something changed: a picture of it, sixty a second at most, and the last change always.
static void changed(void) {
    gDirty = YES;
    if (gWaiting) return;
    gWaiting = YES;
    double wait = MAX(0, gLast + 1.0 / 60 - now());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), gWork, ^{ draw(); });
}

static id<SimContext> screenOf(id<SimContext> device) {
    for (id<SimContext> port in [(id<SimContext>)[device io] ioPorts]) {
        if (![port respondsToSelector:@selector(descriptor)]) continue;
        id<SimContext> d = [port descriptor];
        if (![d respondsToSelector:@selector(framebufferSurface)] || ![d respondsToSelector:NSSelectorFromString(@"state")]) continue;
        id<SimContext> state = ((id (*)(id, SEL))objc_msgSend)(d, NSSelectorFromString(@"state"));
        // 0 is the phone's own screen; others are a second display or a car's.
        if ([state respondsToSelector:@selector(displayClass)] && [state displayClass] != 0) continue;
        return d;
    }
    return nil;
}

static void *sym(const char *n) { return dlsym(RTLD_DEFAULT, n); }

int main(int argc, const char **argv) { @autoreleasepool {
    if (argc < 2) fail(@"which simulator?");
    signal(SIGPIPE, SIG_IGN);
    if (argc > 2 && atoi(argv[2]) >= 200) gMost = atoi(argv[2]);
    NSString *udid = @(argv[1]).uppercaseString, *dev = NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"];
    if (!dev.length) {
        char link[1024]; ssize_t n = readlink("/var/db/xcode_select_link", link, sizeof link - 1);
        dev = n > 0 ? [[NSString alloc] initWithBytes:link length:(NSUInteger)n encoding:NSUTF8StringEncoding] : @"/Applications/Xcode.app/Contents/Developer";
    }
    if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW | RTLD_GLOBAL)) fail(@(dlerror() ?: "no CoreSimulator"));
    BOOL kit = NO;
    for (NSString *p in @[@"../SharedFrameworks", @"Library/PrivateFrameworks"])
        if (!kit) kit = dlopen([[dev stringByAppendingPathComponent:p] stringByAppendingPathComponent:@"SimulatorKit.framework/SimulatorKit"].UTF8String, RTLD_NOW | RTLD_GLOBAL) != NULL;
    if (!kit) say([NSString stringWithFormat:@"no touch: %s", dlerror() ?: "no SimulatorKit"]);

    gWork = dispatch_queue_create("screen", DISPATCH_QUEUE_SERIAL);
    gOut = dispatch_queue_create("out", DISPATCH_QUEUE_SERIAL);
    NSError *e = nil;
    Class<SimContext> contexts = (Class<SimContext>)NSClassFromString(@"SimServiceContext");
    id<SimContext> device = nil;
    @try {
        id<SimContext> devices = [(id<SimContext>)[contexts sharedServiceContextForDeveloperDir:dev error:&e] defaultDeviceSetWithError:&e];
        device = [devices devicesByUDID][[[NSUUID alloc] initWithUUIDString:udid]];
        if (!device) fail(e.localizedDescription ?: @"no such simulator");
        if ([device state] != 3) fail(@"off");
        gDescriptor = screenOf(device);
        if (!gDescriptor) fail(@"no screen");
        NSUUID *me = NSUUID.UUID;
        [gDescriptor registerCallbackWithUUID:me ioSurfacesChangeCallback:^(id a, id b) { dispatch_async(gWork, ^{ changed(); }); }];
        [gDescriptor registerCallbackWithUUID:me damageRectanglesCallback:^(NSArray *r) { dispatch_async(gWork, ^{ changed(); }); }];
    } @catch (NSException *x) { fail(x.reason ?: x.name); }
    dispatch_async(gWork, ^{ changed(); });

    Class hid = NSClassFromString(@"_TtC12SimulatorKit24SimDeviceLegacyHIDClient");
    MouseMessage mouse = (MouseMessage)sym("IndigoHIDMessageForMouseNSEvent");
    KeyMessage key = (KeyMessage)sym("IndigoHIDMessageForKeyboardArbitrary");
    ButtonMessage button = (ButtonMessage)sym("IndigoHIDMessageForButton");
    if (hid && [hid instancesRespondToSelector:@selector(initWithDevice:error:)]) gHID = [(id<SimContext>)[hid alloc] initWithDevice:device error:&e];
    say(gHID && mouse ? @"touch" : [NSString stringWithFormat:@"no touch: %@", e.localizedDescription ?: @"SimulatorKit is another one"]);
    void (^send)(void *) = ^(void *m) { if (m && gHID) [gHID sendWithMessage:m freeWhenDone:YES completionQueue:gWork completion:nil]; };

    // A simulator that is turned off: nothing comes any more.
    dispatch_source_t eye = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gWork);
    dispatch_source_set_timer(eye, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 4);
    dispatch_source_set_event_handler(eye, ^{ if ([device state] != 3) fail(@"off"); });
    dispatch_resume(eye);

    char line[256];
    while (fgets(line, sizeof line, stdin)) { @autoreleasepool {
        char what = line[0], word[32] = ""; double x = 0, y = 0; int edge = 0, usage = 0, down = 0;
        if ((what == 'd' || what == 'm' || what == 'u') && mouse && sscanf(line + 1, "%lf %lf %d", &x, &y, &edge) >= 2) {
            CGPoint p = CGPointMake(MIN(1, MAX(0, x)), MIN(1, MAX(0, y)));
            send(mouse(&p, NULL, 0x32, what == 'd' ? 1 : what == 'u' ? 2 : 6, (NSUInteger)edge, CGSizeMake(1, 1)));
        } else if (what == 'k' && key && sscanf(line + 1, "%d %d", &usage, &down) == 2) {
            send(key((uint32_t)usage, down ? 1 : 2));
        } else if (what == 'b' && button && sscanf(line + 1, "%31s", word) == 1) {
            uint32_t which = strcmp(word, "lock") == 0 ? 1 : 0;
            send(button(which, 1, 0x33)); usleep(60000); send(button(which, 2, 0x33));
        }
    } }
    usleep(150000);
    return 0;
} }
