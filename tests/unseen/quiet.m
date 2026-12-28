// Loaded into the test runs of the app: no Dock icon, nothing in the menu bar, no focus taken, every window under the
// desktop's icons, and the real pointer and keyboard are never touched, so nobody working on this Mac notices them.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

static NSInteger under(void) { return CGWindowLevelForKey(kCGDesktopWindowLevelKey) + 1; }
static void swap(Class c, SEL s, IMP n, IMP *old) { Method m = class_getInstanceMethod(c, s); if (m) { *old = method_getImplementation(m); class_replaceMethod(c, s, n, method_getTypeEncoding(m)); } }

static BOOL (*oPolicy)(id, SEL, NSInteger);
static BOOL qPolicy(id self, SEL s, NSInteger p) { return oPolicy(self, s, NSApplicationActivationPolicyAccessory); }
static void qNothing(id self, SEL s) {}
static void qNothingB(id self, SEL s, BOOL b) {}
static void (*oLevel)(id, SEL, NSInteger);
static void qLevel(id self, SEL s, NSInteger l) { oLevel(self, s, under()); }
static void low(NSWindow *w) {
    if (oLevel && w.level != under()) oLevel(w, @selector(setLevel:), under());
    w.collectionBehavior = (w.collectionBehavior & ~(NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorManaged | NSWindowCollectionBehaviorParticipatesInCycle))
        | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
}
static void (*oFront)(id, SEL, id), (*oKey)(id, SEL, id), (*oRegardless)(id, SEL), (*oWindow)(id, SEL, NSInteger, NSInteger);
static void qFront(id self, SEL s, id a) { low(self); oFront(self, s, a); }
static void qKey(id self, SEL s, id a) { low(self); oKey(self, s, a); }
static void qRegardless(id self, SEL s) { low(self); oRegardless(self, s); }
static void qWindow(id self, SEL s, NSInteger p, NSInteger r) { if (p != 0) low(self); oWindow(self, s, p, r); }

// A window stays as large as the test makes it: macOS cuts it to the screen, and GitHub's Macs have a small one, so clicks missed.
static NSRect qWhole(id self, SEL s, NSRect r, NSScreen *screen) { return r; }

// And the screen it stands on is a normal one: panels are placed by it, and on a small one macOS puts them elsewhere.
static NSRect (*oFrame)(id, SEL), (*oRoom)(id, SEL);
static BOOL small(NSRect r) { return r.size.width < 1440 || r.size.height < 900; }
static NSRect qFrame(id self, SEL s) { NSRect r = oFrame(self, s); return small(r) ? NSMakeRect(0, 0, 1728, 1117) : r; }
static NSRect qRoom(id self, SEL s) { return small(oFrame(self, @selector(frame))) ? NSMakeRect(0, 0, 1728, 1079) : oRoom(self, s); }

// A panel is there at once: macOS says that it shows only after its animation, which takes long without a graphics chip.
static void (*oShow)(id, SEL, NSRect, id, NSRectEdge);
static void qShow(id self, SEL s, NSRect r, id v, NSRectEdge e) { ((NSPopover *)self).animates = NO; oShow(self, s, r, v, e); }

static void qPost(CGEventTapLocation t, CGEventRef e) {}
static CGError qWarp(CGPoint p) { return kCGErrorSuccess; }
static CGError qMove(CGDirectDisplayID d, CGPoint p) { return kCGErrorSuccess; }
static void qBeep(void) {}
#define INTERPOSE(n, o) __attribute__((used)) static struct { const void *a; const void *b; } _i_##o __attribute__((section("__DATA,__interpose"))) = { (const void *)&n, (const void *)&o };
INTERPOSE(qPost, CGEventPost)
INTERPOSE(qWarp, CGWarpMouseCursorPosition)
INTERPOSE(qMove, CGDisplayMoveCursorToPoint)
INTERPOSE(qBeep, NSBeep)

// The app's menu bar item is made and stays hidden, whatever the app asks for.
static void (*oVisible)(id, SEL, BOOL);
static void qVisible(id self, SEL s, BOOL v) { oVisible(self, s, NO); }
static id (*oItem)(id, SEL, CGFloat);
static id qItem(id self, SEL s, CGFloat length) { NSStatusItem *i = oItem(self, s, length); i.visible = NO; return i; }

// COWORKER_SETTINGS=<name>: settings of its own instead of the ones all test runs share, so that several can run at once (publish.sh).
static NSUserDefaults *own;
static id qStandard(id self, SEL s) { return own; }

__attribute__((constructor)) static void quiet(void) {
    @autoreleasepool {
        unsetenv("DYLD_INSERT_LIBRARIES");      // what the app starts (the CLIs, git) runs as always
        if (![NSProcessInfo.processInfo.processName isEqualToString:@"CoworkerCode"]) return;
        const char *name = getenv("COWORKER_SETTINGS");
        if (name && *name) {
            own = [[NSUserDefaults alloc] initWithSuiteName:@(name)];
            method_setImplementation(class_getClassMethod(NSUserDefaults.class, @selector(standardUserDefaults)), (IMP)qStandard);
        }
        Class a = NSApplication.class, w = NSWindow.class; IMP none;
        swap(a, @selector(setActivationPolicy:), (IMP)qPolicy, (IMP *)&oPolicy);
        swap(a, @selector(activateIgnoringOtherApps:), (IMP)qNothingB, &none);
        swap(a, @selector(activate), (IMP)qNothing, &none);
        swap(a, @selector(requestUserAttention:), (IMP)qNothingB, &none);
        swap(NSStatusItem.class, @selector(setVisible:), (IMP)qVisible, (IMP *)&oVisible);
        swap(NSStatusBar.class, @selector(statusItemWithLength:), (IMP)qItem, (IMP *)&oItem);
        swap(w, @selector(setLevel:), (IMP)qLevel, (IMP *)&oLevel);
        swap(NSPopover.class, @selector(showRelativeToRect:ofView:preferredEdge:), (IMP)qShow, (IMP *)&oShow);
        swap(NSScreen.class, @selector(frame), (IMP)qFrame, (IMP *)&oFrame);
        swap(NSScreen.class, @selector(visibleFrame), (IMP)qRoom, (IMP *)&oRoom);
        swap(w, @selector(constrainFrameRect:toScreen:), (IMP)qWhole, &none);
        swap(w, @selector(orderFront:), (IMP)qFront, (IMP *)&oFront);
        swap(w, @selector(makeKeyAndOrderFront:), (IMP)qKey, (IMP *)&oKey);
        swap(w, @selector(orderFrontRegardless), (IMP)qRegardless, (IMP *)&oRegardless);
        swap(w, @selector(orderWindow:relativeTo:), (IMP)qWindow, (IMP *)&oWindow);
    }
}
