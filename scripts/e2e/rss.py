#!/usr/bin/env python3
"""Resident size of a pid in KB, without ps (libproc). Prints 0 when the pid is gone."""
import ctypes, sys
lib = ctypes.CDLL("/usr/lib/libproc.dylib")
class TaskInfo(ctypes.Structure):
    _fields_ = [("virt", ctypes.c_uint64), ("res", ctypes.c_uint64), ("user", ctypes.c_uint64), ("sys", ctypes.c_uint64),
                ("tu", ctypes.c_uint64), ("ts", ctypes.c_uint64), ("pf", ctypes.c_int32), ("pi", ctypes.c_int32),
                ("csw", ctypes.c_int32), ("mt", ctypes.c_int32), ("tc", ctypes.c_int32), ("rt", ctypes.c_int32),
                ("rs", ctypes.c_int32), ("pad", ctypes.c_int32 * 4)]
ti = TaskInfo()
n = lib.proc_pidinfo(int(sys.argv[1]), 4, 0, ctypes.byref(ti), ctypes.sizeof(ti))
print(ti.res // 1024 if n > 0 else 0)
