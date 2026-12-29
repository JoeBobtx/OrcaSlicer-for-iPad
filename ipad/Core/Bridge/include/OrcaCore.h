// OrcaCore.h: the contract between the C++ core (Core/ implements it) and the
// Swift app (App/ uses it; its mock build has a Swift engine with the
// same protocols). It mirrors the Android port's JNI surface (Native.kt), with
// OpenGL replaced by Metal. Rules for changing it are in Docs/contracts/README.md:
// additive changes only.
//
// Crash guard: no C++ exception ever crosses this header. Every method catches
// std::exception and (...) and reports the failure as an NSError in OCErrorDomain.
// Methods without an error path log the failure and return a neutral value.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@class CAMetalLayer;
@protocol MTLDevice;

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Errors

extern NSErrorDomain const OCErrorDomain;
/// userInfo key: the C++ exception type name, e.g. "Slic3r::SlicingError".
extern NSString * const OCErrorCxxTypeKey;
/// userInfo key: the command that failed.
extern NSString * const OCErrorCommandKey;

typedef NS_ERROR_ENUM(OCErrorDomain, OCErrorCode) {
    OCErrorUsage = 1,        ///< unknown command, missing or bad argument (CommandError)
    OCErrorInvalidConfig,    ///< bad preset or option value (BadOptionValueException, ...)
    OCErrorIO,               ///< file read/write failed (FileIOError, ...)
    OCErrorSlicing,          ///< slicing or validation error (SlicingError, ...)
    OCErrorCanceled,         ///< the job was canceled (CanceledException)
    OCErrorOutOfMemory,      ///< std::bad_alloc
    OCErrorInternal,         ///< any other std::exception, or catch(...)
};

#pragma mark - Engine

/// The engine: app config, presets, the project (model + plates), jobs.
/// Mirrors Native.init / call / pure / tr. One engine per app process in round 2
/// (one project). Later rounds may add project ids for multiple windows.
@protocol OCEngine <NSObject>

/// Runs a command from the core's command table (Core::add_command) on the core's
/// serial engine queue. `args` and the result are JSON-compatible (NSDictionary,
/// NSArray, NSString, NSNumber, NSNull). The completion runs on the main queue.
/// Swift sees this as `func call(_:args:) async throws -> [String: Any]`.
- (void)call:(NSString *)command
        args:(NSDictionary<NSString *, id> *)args
  completion:(void (^)(NSDictionary<NSString *, id> * _Nullable result,
                       NSError * _Nullable error))completion;

/// A "pure" command (Core::add_pure_command: no shared state, e.g. colour math).
/// Runs synchronously on the caller's thread without the engine lock.
- (nullable NSDictionary<NSString *, id> *)pure:(NSString *)command
                                           args:(NSDictionary<NSString *, id> *)args
                                          error:(NSError **)error;

/// Translates a UI string the way the desktop's _L() does. Returns `text` if none.
- (NSString *)translate:(NSString *)text context:(nullable NSString *)context;

/// Events from the core (Host::event(kind, data)), delivered on the main queue.
/// Kinds include "progress", "toast", "project", "slice", "slice_started",
/// "presets", "preview", "redraw", "gizmo_changed", "select_tab".
/// Payloads are documented in Docs/contracts/events.md, written by r2-core.
@property (nonatomic, copy, nullable) void (^onEvent)(NSString *kind,
                                                      NSDictionary<NSString *, id> *data);

// Questions (added 2026-11-11, round 5; optional so existing conformers still compile). The core's modal questions
// (Host::ask: message boxes, unsaved changes, the STEP mesh dialog ...) arrive as "ask" events with an `id`. After
// setAnswersQuestions:YES a question with `wait: true` blocks the thread that asked until answerQuestion:answer:
// is called with that id; without it every question gets its default answer at once. Rules and the answer keys of
// each kind: Docs/contracts/events.md, "Questions wait for the app's answer".
@optional
- (void)setAnswersQuestions:(BOOL)on;
/// Any thread. `answer` {} is the dialog's default button. NO when the id is unknown or already answered.
- (BOOL)answerQuestion:(NSInteger)questionId answer:(NSDictionary<NSString *, id> *)answer;
@end

#pragma mark - Viewport

typedef NS_ENUM(NSInteger, OCDesignTouch) {
    OCDesignTouchPress, OCDesignTouchDrag, OCDesignTouchRelease, OCDesignTouchCancel, OCDesignTouchDoubleTap, OCDesignTouchLongPress, OCDesignTouchHover
};

/// One 3D view (plate, models, gizmos, Preview), drawn with Metal into a
/// CAMetalLayer the app owns. Mirrors Native.gl* and vp*. All methods run on the
/// main thread. Coordinates are in view points, origin at the top left; the core
/// multiplies by `scale` itself.
@protocol OCViewport <NSObject>

// Surface lifecycle (replaces glCreated / glResize / glDraw).
- (void)attachToLayer:(CAMetalLayer *)layer device:(id<MTLDevice>)device;
- (void)resizeToWidth:(CGFloat)width height:(CGFloat)height scale:(CGFloat)scale;
/// Live window resizing (UIWindowScene isInteractivelyResizing). While YES, resizeTo… updates
/// the camera aspect and picking on every call but keeps the drawable's size (the layer scales
/// it), so the drawable is not reallocated per step; NO applies the final size once. Rotation:
/// set the layer's presentsWithTransaction to YES around the transition and drawFrame presents
/// in the same transaction. `scale` above becomes the layer's contentsScale (displayScale).
@optional   // added 2026-11-03: optional, so existing conformers (the app's MockViewport) still compile
- (void)setLiveResize:(BOOL)live;
/// D52: several canvases (File > New Window) each keep their own tab, camera and size. The canvas the user works in
/// says so here (its window became key): commands that name no canvas (a menu's view command, a gizmo's panel) use its
/// camera and tab.
- (void)becomeActive;
/// T29: the last frame's timings (`cpu_ms`, `gpu_ms`: the core's encode and the GPU's time) for Preferences >
/// Graphics "Show render timings" (GLCanvas3D::_render_fps_overlay).
- (NSDictionary<NSString *, id> *)frameStats;
@required
/// Draws one frame. Returns YES while the view is animating and wants another frame.
/// The app pauses its display link on NO and resumes it on input or a "redraw" event.
- (BOOL)drawFrame;

// Camera (vpOrbit, vpPan, vpZoom, vpView, vpZoomTo).
- (void)orbitByDX:(CGFloat)dx dy:(CGFloat)dy;
- (void)panByDX:(CGFloat)dx dy:(CGFloat)dy;
/// T77: moves the view `share` of the way (0–1) until the selection lies between two heights of the canvas (points).
/// NO: it already does, or nothing is selected.
- (BOOL)revealSelectionFromTop:(CGFloat)top toBottom:(CGFloat)bottom share:(CGFloat)share NS_SWIFT_NAME(revealSelection(top:bottom:share:));
/// factor > 1 zooms in, around the point (x, y).
- (void)zoomBy:(CGFloat)factor atX:(CGFloat)x y:(CGFloat)y;
/// name: "iso", "top", "bottom", "front", "rear", "left", "right".
- (void)setView:(NSString *)name;
/// what: "plate", "selection", "all".
- (void)zoomTo:(NSString *)what;

// Picking and dragging (vpPick, vpDragStart/Move/End).
/// What is under the point, e.g. {kind: "object"|"gizmo"|"plate"|"empty", object: id, ...}.
/// Round 6: kind "busy" (hit NO) when the engine lock stayed busy for 100 ms and the scene copy is older than the
/// model's last change: nothing is named from the old layout; the app retries on a later frame (as a dragStart NO).
- (NSDictionary<NSString *, id> *)pickAtX:(CGFloat)x y:(CGFloat)y;
/// Starts a drag on a gizmo grabber or a selected object. NO means nothing was grabbed:
/// the app then treats the gesture as camera movement.
- (BOOL)dragStartAtX:(CGFloat)x y:(CGFloat)y;
- (void)dragMoveToX:(CGFloat)x y:(CGFloat)y;
/// Ends the drag. The result describes the change and may be empty. Round 5: a drag that changes the model carries
/// `commit: {command, args}`; the app runs that command (it takes the undo step). Docs/contracts/commands.md.
- (NSDictionary<NSString *, id> *)dragEnd;
/// iPad addition: pointer hover highlight (mouse, trackpad, Pencil hover).
/// Pass NAN, NAN when the pointer leaves the view.
- (void)hoverAtX:(CGFloat)x y:(CGFloat)y;

/// T72: a touch in the Design view (cad.view.open), for the desktop's sketch tool and its handles.
/// YES: the tool has the gesture. NO on a press: the finger moves the camera; still send its drags and its release.
/// modifiers: 1 Option, 2 Control or Command, 4 Shift.
- (BOOL)designTouch:(OCDesignTouch)kind atX:(CGFloat)x y:(CGFloat)y modifiers:(NSInteger)modifiers;

// Variable layer height: a touch on the bar in the view edits the layer heights (vpLayersPress/Move/Release). NO: not on the bar.
// action: 0 add detail, 1 remove detail, 2 reset to base, 3 smoothing (a mouse button with Shift); -1 the panel's touch action.
- (BOOL)layersPressAtX:(CGFloat)x y:(CGFloat)y action:(NSInteger)action;
- (void)layersMoveToX:(CGFloat)x y:(CGFloat)y;
- (void)layersRelease;

// Mode and overlays (vpPreview, previewSet, vpOverlay, vpUiScale, vpShift).
- (void)setPreview:(BOOL)on plate:(NSInteger)plate;
/// Round 6 (T26): `on` = the view draws the Preview's toolpaths; `previewShown` = the Preview tab shows (the auto
/// re-slice runs only then). A Preview tab drawing the model of a plate with no valid result: on NO, previewShown YES.
/// setPreview:plate: is this with previewShown = on. Replaces slice.preview_shown (still accepted).
- (void)setPreview:(BOOL)on plate:(NSInteger)plate shown:(BOOL)previewShown;
/// e.g. {layer_min, layer_max, view_type, visible_features...}: same keys as previewSet.
- (void)previewSet:(NSDictionary<NSString *, id> *)args;
/// State the native UI draws over the view (labels, slider positions, ...).
- (NSDictionary<NSString *, id> *)overlay;
- (void)setUIScale:(CGFloat)scale;
/// The canvas edges the app's bars cover, in points (round 6): the navigator, the Assembly view's panels and Return are
/// laid out inside them. Call it on every layout.
- (void)setSafeInsetsTop:(CGFloat)top left:(CGFloat)left bottom:(CGFloat)bottom right:(CGFloat)right;
/// Shift held (gizmo snapping), from a hardware keyboard.
- (void)setShift:(BOOL)down;
/// Control (Command) held, from a hardware keyboard: a scale drag that starts with it scales one side (round 6 Part C).
- (void)setControl:(BOOL)down;

// Taps on special targets (vpComTap, vpNavTouch, vpPaintTap). Each returns YES if consumed.
- (BOOL)centerOfMassTapAtX:(CGFloat)x y:(CGFloat)y;
/// action: 0 = down, 1 = move, 2 = up.
- (BOOL)navigatorTouchAtX:(CGFloat)x y:(CGFloat)y action:(NSInteger)action;
- (BOOL)paintTapAtX:(CGFloat)x y:(CGFloat)y;
@optional   // added 2026-11-11 (round 5): off by default, the Metal renderer does not draw the navigator; while off,
            // navigatorTouchAtX:y:action: returns NO and takes no touch. Docs/contracts/commands.md.
- (void)setNavigatorTouchEnabled:(BOOL)on;
@end

#pragma mark - Factory

/// The real core. The app references this class only when built with the
/// ORCA_CORE compilation condition (OrcaCore.xcframework linked); otherwise it uses its mocks.
@interface OCCore : NSObject
/// resources: a folder holding OrcaCore.metallib and profiles/ (system vendors).
/// data: the desktop-style data dir in the sandbox (system/, user/<folder>/...).
/// language: e.g. "en".
+ (nullable id<OCEngine>)engineWithResources:(NSString *)resources
                                        data:(NSString *)data
                                    language:(NSString *)language
                                       error:(NSError **)error;
+ (id<OCViewport>)viewportForEngine:(id<OCEngine>)engine;
@end

NS_ASSUME_NONNULL_END
