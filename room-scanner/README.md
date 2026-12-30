# Room Scanner

A web page that turns an iPhone LiDAR recording into a 3D room with photo textures. Everything runs in the browser.

1. Record a room with [Stray Scanner](https://apps.apple.com/us/app/stray-scanner/id1557051662) (free, iPhone Pro models).
2. Send the recording to a computer and open its folder, or a zip of it, on the page.
3. Turn the room, walk inside, measure, and download it as a `.glb` file.

## How it works

- `web/scan.js` reads the recording and picks the sharpest video frames.
- `engine/` (Rust, compiled to WebAssembly) does the 3D work:
  - `volume.rs` joins the depth maps into one surface and corrects the phone's tracking drift.
  - `cleanup.rs` removes specks, flattens walls and floors, and simplifies.
  - `photos.rs` lines up the photos to a fraction of a pixel.
  - `texture.rs` picks the best photo for each triangle and evens out the colours.
- `web/viewer.js` shows the room.

## Build and test

`./build.sh` compiles the engine into `web/engine-wasm.js` (needs Rust with the `wasm32-unknown-unknown` target). To run the page, serve `web/` from any web server.

The test makes a pretend recording of a room whose true shape is known, builds it, and measures the error. It needs Node 22, ffmpeg, and Python with numpy and Pillow.

    python3 test/pretend.py make /tmp/room          # about 5 minutes
    node test/run.mjs /tmp/room /tmp/room.glb high
    python3 test/pretend.py grade /tmp/room.glb
