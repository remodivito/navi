// A thin C face over DirectComposition, Direct3D 11 and Direct2D for the
// Windows shell. Their headers are C++ only, so Swift calls this instead.
// Every function runs on the thread that called nw_init.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct NWSurface NWSurface;
typedef struct { float r, g, b, a; } NWColor;   // straight (not premultiplied) alpha

/// Creates the shared D3D11, D2D and DirectComposition devices. 0 on success, else the HRESULT.
int32_t nw_init(void);

/// A composition swap chain filling `hwnd`'s client area, `w` by `h` pixels. NULL on failure.
NWSurface *nw_surface_create(void *hwnd, int32_t w, int32_t h);
int32_t nw_surface_resize(NWSurface *s, int32_t w, int32_t h);
void nw_surface_destroy(NWSurface *s);

/// Starts a frame and clears it to transparent.
void nw_begin(NWSurface *s);
/// A radial gradient disc: `stops` positions 0...1 with matching colours (up to 8).
void nw_glow(NWSurface *s, float x, float y, float radius, const float *stops, const NWColor *colours, int32_t count);
void nw_disc(NWSurface *s, float x, float y, float radius, NWColor c);
/// An open polyline with round caps and joins. `xy` holds `count` x, y pairs.
void nw_polyline(NWSurface *s, const float *xy, int32_t count, float width, NWColor c);
/// A closed, filled polygon.
void nw_fill_polygon(NWSurface *s, const float *xy, int32_t count, NWColor c);
/// Ends the frame and presents it without waiting. 0 on success, else the HRESULT.
int32_t nw_end(NWSurface *s);

/// Blocks until the compositor's next frame (DCompositionWaitForCompositorClock,
/// or DwmFlush where that's missing). Returns 1 if the compositor clock was used.
int32_t nw_wait_frame(void);
/// The compositor's refresh period in seconds, or 0 if unknown.
double nw_refresh_period(void);
/// A high-resolution clock in seconds.
double nw_now(void);

// Text and stroke extras (Text.cpp). Strings are UTF-16, not NUL-terminated
// unless noted; `family` is NUL-terminated.

/// Loads font files (NUL-terminated UTF-16 paths) into Navi's private collection.
int32_t nw_fonts_load(const uint16_t *const *paths, int32_t count);
/// Whether a family is in Navi's private collection.
int32_t nw_family_present(const uint16_t *family);
/// The size of `text` laid out at `size` DIPs-as-pixels and `weight` (100–900), wrapped at `maxWidth` if > 0.
int32_t nw_text_measure(const uint16_t *text, int32_t length, const uint16_t *family, float size, int32_t weight,
                        float maxWidth, float *width, float *height);
/// Draws text with its top-left at x, y; a halo of `haloWidth` if its alpha is > 0.
void nw_text(NWSurface *s, const uint16_t *text, int32_t length, const uint16_t *family, float size, int32_t weight,
             float x, float y, float maxWidth, NWColor c, NWColor halo, float haloWidth);
/// A dashed polyline: `dashes` on/off lengths in pixels, starting `offset` pixels in.
void nw_polyline_dashed(NWSurface *s, const float *xy, int32_t count, float width, NWColor c,
                        const float *dashes, int32_t dashCount, float offset);
void nw_round_rect(NWSurface *s, float x, float y, float w, float h, float radius, NWColor fill, NWColor stroke, float strokeWidth);
/// Text with a halo drawn once into a bitmap and reused: x, y is the text's
/// top-left; `clipWidth` > 0 shows only that much of it (a left-to-right wipe).
/// Render thread only.
void nw_text_cached(NWSurface *s, const uint16_t *text, int32_t length, const uint16_t *family, float size, int32_t weight,
                    float x, float y, NWColor c, NWColor halo, float haloWidth, float opacity, float clipWidth);
/// A rounded rect filled with `base`, then every other `cell` square in `cells` (rows offset).
void nw_checker(NWSurface *s, float x, float y, float w, float h, float radius, float cell, NWColor base, NWColor cells);
/// A rounded rect filled top to bottom from `top` to `bottom`, with an optional stroke.
void nw_round_rect_gradient(NWSurface *s, float x, float y, float w, float h, float radius, NWColor top, NWColor bottom,
                            NWColor stroke, float strokeWidth);
/// Navi's ink pane, in pixels: shadow, fill, top sheen, the light's catch, hairline.
typedef struct {
    float x, y, w, h, radius, opacity;
    NWColor fill, hairline;
    float sheenAlpha, sheenDepth;
    float shadowOpacity, shadowBlur, shadowOffset;
    float catchX, catchY, catchRadius;
    NWColor catchColour;
} NWPane;
void nw_pane(NWSurface *s, const NWPane *pane);
/// Fills the surface's `w`×`h` with `c` except a circle (the lesson spotlight).
void nw_dim_except(NWSurface *s, float w, float h, float cx, float cy, float radius, NWColor c);
void nw_clip_push(NWSurface *s, float x, float y, float w, float h);
void nw_clip_pop(NWSurface *s);

// UI Automation (UIA.cpp). Any thread; each call has a 0.4 s timeout.

/// An element: its bounds in physical pixels, its UIA control type id, its name (else its help
/// text), and whether it can be pressed (invoked, selected, toggled or expanded).
typedef struct { int32_t left, top, right, bottom, controlType; uint16_t name[128]; int32_t pressable; } NWElement;
/// The element at a physical pixel, then its parents, up to `capacity`. Returns how many.
int32_t nw_uia_chain(int32_t x, int32_t y, NWElement *out, int32_t capacity);
/// Under whatever covers a physical pixel: down from its top-level window, opening only elements
/// that hold the point, the elements that hold it, up to `capacity` looked at or `budgetMs`. Returns how many.
int32_t nw_uia_under(int32_t x, int32_t y, NWElement *out, int32_t capacity, int32_t budgetMs);
/// Opens the line to a window's app early, so a search under a cover later isn't slowed by the first call.
void nw_uia_warm(void *hwnd);
/// A menu item named `name` (access-key marks, shortcut text and a trailing "…" don't count): on the
/// window's menu bar when `inBar`, else in an open menu anywhere. 1 if found, with its bounds in `out`.
int32_t nw_uia_menu_item(void *hwnd, const uint16_t *name, int32_t inBar, NWElement *out);
/// The rows (list, menu, data and tree items) with a size in `pid`'s windows that reach into the
/// rectangle given in physical pixels: its pop-ups first, the big windows last, within `budgetMs`.
int32_t nw_uia_list_rows(int32_t pid, int32_t left, int32_t top, int32_t right, int32_t bottom,
                         NWElement *out, int32_t capacity, int32_t budgetMs);
/// The focused element: whether it's a password field, and its selected text (none for a password).
int32_t nw_uia_focused(int32_t *isPassword, uint16_t *selected, int32_t capacity);
/// A browser window's address bar text. 1 if found.
int32_t nw_uia_address(void *hwnd, uint16_t *out, int32_t capacity);

// Capture (Capture.cpp). Needs nw_init first.

/// Top-down BGRA pixels, `stride` bytes a row.
typedef struct { uint8_t *pixels; int32_t width, height, stride; } NWImage;

/// Whether Windows Graphics Capture is available here.
int32_t nw_capture_supported(void);
/// One frame of a monitor (an HMONITOR) at its full pixel size, with or without
/// the cursor. Windows marked WDA_EXCLUDEFROMCAPTURE are left out. 0 on
/// success, else the HRESULT; free the image with nw_image_free.
int32_t nw_capture_monitor(void *monitor, int32_t cursor, NWImage *out);
void nw_image_free(NWImage *image);
/// The image scaled to `width` by `height` and encoded as a JPEG at `quality`
/// (0...1). 0 on success, else the HRESULT; free `*data` with nw_free.
int32_t nw_jpeg(const NWImage *image, int32_t width, int32_t height, float quality, uint8_t **data, int32_t *length);
void nw_free(void *p);

// Packaging (Startup.cpp).

/// Whether Navi runs from an installed MSIX package.
int32_t nw_is_packaged(void);
/// The package's startup task (NUL-terminated id): 2 or 4 when it opens at login,
/// 0, 1 or 3 when it doesn't, -1 when there's no such task.
int32_t nw_startup_state(const uint16_t *taskId);
/// Turns it on (returns the new state; the user may have turned it off in Settings) or off (0).
int32_t nw_startup_set(const uint16_t *taskId, int32_t on);

// Mark mode (Burn.cpp): any thread.

/// The image scaled to `width` × `height` into `out` (free it with nw_image_free).
int32_t nw_scale(const NWImage *image, int32_t width, int32_t height, NWImage *out);
/// One user mark, in the image's pixels: kind 0 ring, 1 underline, 2 arrow, 3 point,
/// 4 scribble; a ring or scribble's box, a line's ends, the badge and its number.
typedef struct {
    int32_t kind, number;
    float left, top, right, bottom;
    float x0, y0, x1, y1;
    float badgeX, badgeY;
} NWMarkDraw;
/// Draws the marks into the image in `ink`, each with its numbered badge.
int32_t nw_burn(NWImage *image, const NWMarkDraw *marks, int32_t count, float lineWidth, float badgeRadius, NWColor ink);

// Text recognition (Ocr.cpp).

/// The words Windows' on-device recogniser reads in the image, one line per
/// recognised line, NUL-terminated in `out`. 0 on success, else the HRESULT
/// (E_NOTIMPL when no recognition language is installed).
int32_t nw_ocr(const NWImage *image, uint16_t *out, int32_t capacity);
/// The words read off `image`, one per line: "line x y width height word", in the image's pixels
/// ("line" numbers the recognised line it's on). 0 on success.
int32_t nw_ocr_words(const NWImage *image, uint16_t *out, int32_t capacity);

// Errands (Shell.cpp).

/// The installed apps as the Start menu's Apps folder lists them, Store apps included:
/// "display name, tab, parsing name, newline" per app, NUL-terminated. 0 on success, else the HRESULT.
int32_t nw_apps(uint16_t *out, int32_t capacity);
/// Opens Explorer at the file's folder with the file selected. Nothing is opened or run.
int32_t nw_reveal(const uint16_t *path);
/// Launches an app by its Apps folder parsing name, with an optional argument. 0 on success.
int32_t nw_launch_app(const uint16_t *parsing, const uint16_t *argument);
/// Schedules a Windows notification (toast XML) for a time (Unix seconds). Needs package
/// identity (the installed MSIX); 0 on success, 2 when Navi's notifications are off, else the HRESULT.
int32_t nw_schedule_toast(const uint16_t *xml, int64_t unixSeconds);

/// The file picker, several at once (folders instead when `folders`): one path per line in
/// `out`. 0 when picked, 1 when cancelled, else the HRESULT.
int32_t nw_pick_files(void *owner, int32_t folders, uint16_t *out, int32_t capacity);
/// A shortcut (.lnk) at `link` to `target`. 0 on success, else the HRESULT.
int32_t nw_make_shortcut(const uint16_t *link, const uint16_t *target, const uint16_t *description);

// Files dragged over a window (Drop.cpp), main thread.

/// `event` 0: files came over; 1: they left; 2: dropped, with one path per line in `paths`.
typedef void (*NWDropCallback)(void *context, int32_t event, const uint16_t *paths);
/// Makes `window` an OLE drop target for files. 0 on success, else the HRESULT (then
/// the caller falls back to DragAcceptFiles, which has no drag-over).
int32_t nw_drop_register(void *window, NWDropCallback callback, void *context);
/// Before the window goes.
void nw_drop_revoke(void *window);

// A program in a pseudo-console (Pty.cpp), for `claude setup-token`.

/// Starts `commandLine` in a pseudo-console `columns` wide, with `environment` (a
/// double-NUL-terminated block, or NULL to inherit) in `directory`. NULL if it can't.
void *nw_pty_start(const uint16_t *commandLine, const uint16_t *environment, const uint16_t *directory, int16_t columns);
/// Reads what it's printed so far, without waiting: bytes read, 0 for nothing yet, -1 once it's ended.
int32_t nw_pty_read(void *pty, uint8_t *buffer, int32_t capacity);
int32_t nw_pty_running(void *pty);
/// Ends it if it's still running, and frees everything.
void nw_pty_stop(void *pty);

// Web pages in windows of their own (Web.cpp, WebView2): the note card and the sketch engine.
/// What a page says: 0 loaded, 1 a message (its JSON), 2 trouble (a sentence).
typedef void (*NWWebCallback)(void *context, int32_t event, const uint16_t *text);
/// A hidden window with a page in it: a plain one (`layer` 0) that takes clicks, or a see-through,
/// click-through layer (`layer` 1). NULL if the window can't be made.
void *nw_web_open(int32_t layer, NWWebCallback callback, void *context);
/// Loads a page from its HTML (under 2 MB).
void nw_web_load(void *web, const uint16_t *html);
/// Runs a script on the page, once it has loaded.
void nw_web_run(void *web, const uint16_t *script);
/// Moves and sizes the window, in physical pixels, showing it if `show`.
void nw_web_place(void *web, int32_t x, int32_t y, int32_t width, int32_t height, int32_t show);
void nw_web_hide(void *web);
int32_t nw_web_visible(void *web);
/// The window's frame in physical pixels: left, top, right, bottom.
void nw_web_frame(void *web, int32_t *out);
void nw_web_exclude_from_capture(void *web, int32_t exclude);
void *nw_web_hwnd(void *web);
void nw_web_close(void *web);

#ifdef __cplusplus
}
#endif
