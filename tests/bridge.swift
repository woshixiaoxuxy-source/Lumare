import Foundation

let output = URL(fileURLWithPath: "build/验证 录制", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
var paths = Set<String>()
for mode: Int32 in 0..<4 {
    precondition(lr_begin(output.path, 30, mode & 1 != 0, mode & 2 != 0, 3) == 0)
    let id = lr_id()
    let file = URL(fileURLWithPath: String(cString: lr_path()))
    precondition(file.pathExtension == "mp4" && file.deletingLastPathComponent().path == output.path)
    precondition(paths.insert(file.path).inserted && lr_audio() == mode)
    precondition(lr_event(id &- 1, 2) != 0 && !String(cString: lr_error()).isEmpty)
    for event: Int32 in 1...4 { precondition(lr_event(id, event) == 0) }
    precondition(lr_state() == 0)
}
let size = lr_dimensions(5120, 2880)
precondition(size.width == 4096 && size.height == 2304)
print("Swift ↔ Rust ABI OK")
