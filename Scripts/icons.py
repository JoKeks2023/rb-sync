"""Generate small original deck badges for the macOS app bundles."""
import math
import struct
import sys
import zlib
from pathlib import Path

def integer(value):
    return struct.pack(">I", value)

def chunk(kind, data):
    return integer(len(data)) + kind + data + integer(zlib.crc32(kind + data))

def block(kind, data):
    return kind + integer(8 + len(data)) + data

def badge(label, color, size):
    # Seven-segment inspired strokes, in a 100-point grid.
    strokes = {
        'R': [(0,0,0,30),(0,0,13,0),(13,0,18,5),(18,5,18,11),(18,11,13,16),(13,16,0,16),(7,16,19,30)],
        'B': [(0,0,0,30),(0,0,13,0),(13,0,17,4),(17,4,17,11),(17,11,13,15),(13,15,0,15),(13,15,18,19),(18,19,18,26),(18,26,14,30),(14,30,0,30)],
        'T': [(0,0,20,0),(10,0,10,30)],
        '3': [(0,0,17,0),(17,0,17,30),(4,15,17,15),(0,30,17,30)],
        '4': [(0,0,0,17),(0,17,20,17),(16,0,16,30)]
    }
    unit = 100 / size
    rows = bytearray()
    for j in range(size):
        rows.append(0)
        y = (j + .5) * unit
        for i in range(size):
            x = (i + .5) * unit
            d = math.hypot(max(abs(x-50)-24,0), max(abs(y-50)-24,0))
            alpha = max(0, min(1, (18-d)/unit + .5))
            rows.extend([int(c*(1-y/180)) for c in color] + [round(alpha*255)])
    def line(x,y,a,b,r):
        dx,dy = a-x,b-y
        for j in range(max(0,int((min(y,b)-r-unit)/unit)), min(size,math.ceil((max(y,b)+r+unit)/unit))):
            for i in range(max(0,int((min(x,a)-r-unit)/unit)), min(size,math.ceil((max(x,a)+r+unit)/unit))):
                u,v = (i+.5)*unit-x,(j+.5)*unit-y
                t = max(0,min(1,(u*dx+v*dy)/(dx*dx+dy*dy)))
                k = max(0,min(1,(r-math.hypot(u-t*dx,v-t*dy))/unit+.5))
                offset = j*(size*4+1)+1+4*i
                for c in range(offset,offset+3):
                    rows[c] += round((255-rows[c])*k)
    for n,h in enumerate([2,5,3,8,4,6,2]):
        line(29+7*n, (32 if label else 50)-h*(1 if label else 2.7),
             29+7*n, (32 if label else 50)+h*(1 if label else 2.7),2)
    for n,letter in enumerate(label):
        for x,y,a,b in strokes[letter]:
            line(26+n*29+x,48+y,26+n*29+a,48+b,3)
    header = integer(size)*2 + bytes([8,6,0,0,0])
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',header)+chunk(b'IDAT',zlib.compress(rows))+chunk(b'IEND',b'')

colors = {'':(103,121,254), 'RB':(0,168,240), 'T3':(151,99,246), 'T4':(237,102,45)}
label = sys.argv[1]
sizes = [(b'icp4',16),(b'icp5',32),(b'icp6',64),(b'ic07',128),(b'ic08',256),(b'ic09',512)]
Path(sys.argv[2]).write_bytes(block(b'icns', b''.join(block(k,badge(label,colors[label],s)) for k,s in sizes)))
