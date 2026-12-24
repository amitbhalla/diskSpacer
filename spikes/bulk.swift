import Darwin
import Foundation
// Spike: does getattrlistbulk return clone/private-size info, and at what cost?
let path = CommandLine.arguments[1]; let ext = CommandLine.arguments.count > 2
var al = attrlist(); al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
al.commonattr = attrgroup_t(bitPattern: Int32(bitPattern: UInt32(ATTR_CMN_RETURNED_ATTRS))) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
al.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
if ext { al.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) | attrgroup_t(ATTR_CMNEXT_CLONEID) | attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT) }
let buf = UnsafeMutableRawPointer.allocate(byteCount: 262144, alignment: 8)
var stack = [path], files = 0, alloc: Int64 = 0, priv: Int64 = 0, shown = 0
let t = Date()
while let d = stack.popLast() {
  let fd = open(d, O_RDONLY|O_DIRECTORY|O_NOFOLLOW); if fd < 0 { continue }
  while true {
    let n = getattrlistbulk(fd, &al, buf, 262144, UInt64(FSOPT_PACK_INVAL_ATTRS) | (ext ? UInt64(FSOPT_ATTR_CMN_EXTENDED) : 0))
    if n <= 0 { if n < 0 { print("err", errno, d) }; break }
    var p = buf
    for _ in 0..<n {
      let len = Int(p.load(as: UInt32.self)); var q = p + 4 + 20
      let ref = q.load(as: attrreference_t.self); let name = String(cString: (q + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)); q += 8
      let type = q.load(as: UInt32.self); q += 4
      if type == 2 { stack.append(d + "/" + name) } else {
        files += 1
        let nl = q.load(as: UInt32.self); q += 4
        let a = q.loadUnaligned(as: Int64.self); q += 8; alloc += a
        if ext { let ps = q.loadUnaligned(as: Int64.self); q += 8; let cid = q.loadUnaligned(as: UInt64.self); q += 8; let rc = q.loadUnaligned(as: UInt32.self); priv += ps
          if ps != a && shown < 5 { shown += 1; print(name, "nl", nl, "alloc", a, "priv", ps, "clone", cid, "ref", rc) } }
      }
      p += len
    }
  }
  close(fd)
}
print("files", files, "alloc MB", alloc/1_048_576, "private MB", priv/1_048_576, "sec", Date().timeIntervalSince(t))
