# video

the build includes FFmpeg and the VideoToolbox path for H.264. codec
selection, sample submission and displaying a frame are separate steps.
a working decoder can still leave a blank layer when a surface import
fails.

## from a sample to a frame

VideoToolbox submissions run on a dedicated thread. the session can call
back after submission returns. shutdown drains queued submissions before
invalidating the callback context. keep that ordering when changing seek,
flush or teardown.

the converter keeps up to four released IOSurfaces of at most 4 MiB each.
low-memory devices keep up to two. size, format, color space and usage
must match. the release token orders
the next update. a surface that the compositor still reads cannot serve
as the next writable frame.

## planes and timing

EAGL can bind 8-bit R and RG planes directly when the context exposes the
IOSurface selector and supports two-channel textures. this is the
zero-copy path for those planes. other contexts cannot assume that import.
before iOS 11, the converter maps 8-bit video-range NV12 planes with a
read lock. the frame holds the pixel buffer until the last reader releases
it. the same fallback covers missing IOSurfaces and shared image creation
failures. a later failure to bind a texture still requires separate handling.

the YUV shader reuses conversion uniforms while the color space stays
the same.

video has its own compositor layer. after a delayed display callback the
next refresh sets the deadline. a newer queued frame that covers it can
replace an expired choice. counting decoded frames alone misses this
decision.

## playback checks

try a seek during playback, pause on a frame, change tabs and come back.
repeat in fullscreen. look for an old frame after the seek, a change in
black level, interchanged color planes and drift against audio. close the
tab while samples are queued to exercise the shutdown order.
