# Golden fixtures

Reference outputs captured from the original Python stack (OpenCV / NumPy / SciPy)
by `tools/gen_golden_fixtures.py`. The Swift imaging primitives in
`Sources/FaceSlimCore/Imaging` are asserted against these so the hand-written
ports stay numerically faithful to `cv2`.

Populated in Phase 4.
