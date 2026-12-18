import Foundation

let args = CommandLine.arguments
guard args.count == 3, let expected = Int32(args[2]) else {
    fatalError("usage: check-tracks file.mp4 expected-mask")
}
let actual = lr_movie_tracks(args[1])
print("MP4 samples mask =", actual)
exit(actual == expected ? 0 : 1)
