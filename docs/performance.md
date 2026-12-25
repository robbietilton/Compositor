# App performance

What editing, files and launch cost, measured on the version before the changes described here (2.0) and after. Brush strokes and Camera Raw have benchmarks of their own: [brush-performance.md](brush-performance.md), [camera-raw-performance.md](camera-raw-performance.md).

## Measured on December 21, 2026

Apple M5 Pro, 64 GB, Release builds, nothing else running. Medians of three runs of each build, taken in turn.

**Editing**, in the app's own window: a 4000 × 3000 canvas with 31 layers. Main-thread CPU time for each step, with the menus and panels brought up to date.

| Step | Before | After | Instructions |
| --- | ---: | ---: | ---: |
| Select a layer | 50.8 ms | 8.2 ms | −88% |
| Switch tools | 36.7 ms | 22.9 ms | −41% |
| Nudge a layer | 18.1 ms | 8.9 ms | −47% |
| Move a layer | 14.9 ms | 6.4 ms | −64% |
| Zoom | 10.8 ms | 5.7 ms | −63% |
| Drag a marquee | 10.5 ms | 5.4 ms | −76% |
| Undo and redo | 9.9 ms | 6.8 ms | −24% |
| Show or hide a layer | 9.6 ms | 6.4 ms | −25% |
| Brush size | 9.5 ms | 7.4 ms | −61% |
| Pan | 5.4 ms | 5.1 ms | −26% |
| Brush stroke | 4.1 ms | 3.5 ms | −13% |

Times move by up to a third from run to run as the chip changes speed; the instructions the app runs (all threads) don't.

**Files**, a project of eight 12-megapixel layers, and Copy on a 24-megapixel layer:

| | Before | After |
| --- | ---: | ---: |
| Save, one layer changed | 1788 ms | 258 ms |
| Save, first time | 1772 ms | 429 ms |
| Open a project | 1385 ms | 270 ms |
| Write a PSD | 1032 ms | 291 ms |
| Read a PSD | 555 ms | 107 ms |
| Copy | 454 ms | 15 ms |

**Launch**, to the window on screen: 460 and 438 ms before, 386 and 398 ms after (two rounds of six launches each). An empty SwiftUI app takes about 190 ms on the same Mac.

## What to keep in mind

- `session.document` and `session.transformEdit` are each observed whole, so a view or menu reading one is updated at every step of an edit. Views that need only whether there's a canvas, or a transform, read `hasDocument` and `transformPhase`.
- What changes with every step (the zoom, a selection's size) is read in small views of its own, as `EditorStatusBar` is, not in `ContentView`'s body.
- `.id(activeLayerID)` makes a view's native controls again for each layer selected. `TransformInspector` and `LayerAppearanceControls` reset their fields themselves instead.
- `ParallelWork.map` works on a project's layers several at once, fewer when they're large, to keep memory in hand.
- `ProjectStore` keeps the files of layers as last saved, up to 1/64 of the Mac's memory, and writes them again while the layer's pixels are the same image.

## Reproduce

Run it alone. `TEST_RUNNER_` forwards the variable to the test host; results are the lines starting with `AUDIT`.

```sh
TEST_RUNNER_PERFORMANCE_AUDIT=1 xcodebuild -project Compositor.xcodeproj -scheme Compositor \
  -configuration Release -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO ENABLE_TESTABILITY=YES \
  -enableCodeCoverage NO -parallel-testing-enabled NO \
  -only-testing:CompositorTests/PerformanceAuditTests test
```

`TEST_RUNNER_PERFORMANCE_AUDIT_STEP="move a layer"` repeats one editing step, to look at in Instruments.
