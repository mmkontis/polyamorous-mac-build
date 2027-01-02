import ctypes,time,sys
ca=ctypes.CDLL('/System/Library/Frameworks/CoreAudio.framework/CoreAudio')
class A(ctypes.Structure): _fields_=[('s',ctypes.c_uint32),('c',ctypes.c_uint32),('e',ctypes.c_uint32)]
f=lambda x:int.from_bytes(x.encode(),'big'); a=A(f('dOut'),f('glob'),0); d=ctypes.c_uint32(); n=ctypes.c_uint32(4); t=time.time()
r=ca.AudioObjectGetPropertyData(1,ctypes.byref(a),0,None,ctypes.byref(n),ctypes.byref(d)); print('answered',r,'device',d.value,'in %.2f s'%(time.time()-t))
