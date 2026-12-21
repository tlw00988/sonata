#include "layer_dock.h"

#include <cairo.h>
#include <math.h>
#include <pango/pangocairo.h>

#ifdef HAVE_GTK_LAYER_SHELL
#include <gtk-layer-shell/gtk-layer-shell.h>
#endif

namespace {

constexpr int kWindowWidth = 436;
constexpr int kWindowHeight = 76;
constexpr double kPadX = 8.0;
constexpr double kPadY = 10.0;
constexpr double kPillWidth = kWindowWidth - kPadX * 2.0;
constexpr double kPillHeight = kWindowHeight - kPadY * 2.0;
constexpr double kPillRadius = kPillHeight / 2.0;

constexpr double kBtnRadius = 16.0;
constexpr double kBtnSpacing = 36.0;
constexpr double kBtnsRightMargin = 26.0;
constexpr double kGripWidth = 26.0;

enum class HoverTarget {
  kNone,
  kGrip,
  kProgress,
  kPrev,
  kPlayPause,
  kNext,
};

struct ColorRGB {
  double r;
  double g;
  double b;
};

static ColorRGB ParseHexColor(const char* hex, ColorRGB fallback) {
  if (hex == nullptr || hex[0] != '#' || g_utf8_strlen(hex, -1) != 7) {
    return fallback;
  }
  unsigned int rv = 0;
  unsigned int gv = 0;
  unsigned int bv = 0;
  if (sscanf(hex + 1, "%02x%02x%02x", &rv, &gv, &bv) != 3) {
    return fallback;
  }
  return {rv / 255.0, gv / 255.0, bv / 255.0};
}

static void RoundedRectPath(cairo_t* cr, double x, double y, double w, double h,
                            double r) {
  const double radius = fmin(r, fmin(w / 2.0, h / 2.0));
  cairo_new_sub_path(cr);
  cairo_arc(cr, x + w - radius, y + radius, radius, -M_PI / 2.0, 0);
  cairo_arc(cr, x + w - radius, y + h - radius, radius, 0, M_PI / 2.0);
  cairo_arc(cr, x + radius, y + h - radius, radius, M_PI / 2.0, M_PI);
  cairo_arc(cr, x + radius, y + radius, radius, M_PI, 3.0 * M_PI / 2.0);
  cairo_close_path(cr);
}

static gchar* FormatMs(gint64 ms) {
  if (ms < 0) ms = 0;
  const gint64 total_sec = ms / 1000;
  const gint64 min = total_sec / 60;
  const gint64 sec = total_sec % 60;
  return g_strdup_printf("%" G_GINT64_FORMAT ":%02" G_GINT64_FORMAT, min, sec);
}

}  // namespace

struct _LayerDock {
  FlMethodChannel* channel;
  GtkWindow* window;
  GtkWidget* canvas;
  gboolean visible;
  gboolean is_layer_shell;

  // State mirrored from Dart PlayerState.
  gchar* title;
  gchar* artist;
  gchar* lyric;
  gboolean playing;
  double progress;
  gint64 duration_ms;
  gint64 position_ms;
  ColorRGB accent;
  gboolean is_dark;

  // Pointer interaction state.
  HoverTarget hover;
  double hover_progress;
  gboolean dragging;
  gboolean moving_window;
  gboolean has_custom_pos;
  double pos_x;
  double pos_y;
  double drag_offset_x;
  double drag_offset_y;
  int monitor_w;
  int monitor_h;
};

static double GetButtonCenterX(int index_from_right) {
  // index_from_right: 0 = Next, 1 = Play/Pause, 2 = Prev
  return kPadX + kPillWidth - kBtnsRightMargin - index_from_right * kBtnSpacing;
}

static double GetButtonCenterY() { return kPadY + kPillHeight / 2.0; }

static HoverTarget HitTest(double x, double y, double* out_progress) {
  const double cy = GetButtonCenterY();
  const double dx_next = x - GetButtonCenterX(0);
  const double dy_next = y - cy;
  if (dx_next * dx_next + dy_next * dy_next <= kBtnRadius * kBtnRadius) {
    return HoverTarget::kNext;
  }

  const double dx_play = x - GetButtonCenterX(1);
  const double dy_play = y - cy;
  if (dx_play * dx_play + dy_play * dy_play <= kBtnRadius * kBtnRadius) {
    return HoverTarget::kPlayPause;
  }

  const double dx_prev = x - GetButtonCenterX(2);
  const double dy_prev = y - cy;
  if (dx_prev * dx_prev + dy_prev * dy_prev <= kBtnRadius * kBtnRadius) {
    return HoverTarget::kPrev;
  }

  if (x >= kPadX && x <= kPadX + kGripWidth && y >= kPadY &&
      y <= kPadY + kPillHeight) {
    return HoverTarget::kGrip;
  }

  if (x >= kPadX && x <= kPadX + kPillWidth && y >= kPadY &&
      y <= kPadY + kPillHeight) {
    if (out_progress != nullptr) {
      double p = (x - kPadX) / kPillWidth;
      *out_progress = p < 0.0 ? 0.0 : (p > 1.0 ? 1.0 : p);
    }
    return HoverTarget::kProgress;
  }
  return HoverTarget::kNone;
}

static void DrawIconPrev(cairo_t* cr, double cx, double cy, gboolean is_dark) {
  if (is_dark) {
    cairo_set_source_rgba(cr, 0.96, 0.96, 0.98, 0.95);
  } else {
    cairo_set_source_rgba(cr, 0.12, 0.13, 0.18, 0.88);
  }
  cairo_rectangle(cr, cx - 6.0, cy - 5.5, 2.0, 11.0);
  cairo_fill(cr);

  cairo_move_to(cr, cx - 3.5, cy);
  cairo_line_to(cr, cx + 5.5, cy - 5.5);
  cairo_line_to(cr, cx + 5.5, cy + 5.5);
  cairo_close_path(cr);
  cairo_fill(cr);
}

static void DrawIconNext(cairo_t* cr, double cx, double cy, gboolean is_dark) {
  if (is_dark) {
    cairo_set_source_rgba(cr, 0.96, 0.96, 0.98, 0.95);
  } else {
    cairo_set_source_rgba(cr, 0.12, 0.13, 0.18, 0.88);
  }
  cairo_move_to(cr, cx + 3.5, cy);
  cairo_line_to(cr, cx - 5.5, cy - 5.5);
  cairo_line_to(cr, cx - 5.5, cy + 5.5);
  cairo_close_path(cr);
  cairo_fill(cr);

  cairo_rectangle(cr, cx + 4.0, cy - 5.5, 2.0, 11.0);
  cairo_fill(cr);
}

static void DrawIconPlay(cairo_t* cr, double cx, double cy) {
  cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.98);
  cairo_move_to(cr, cx - 4.0, cy - 6.5);
  cairo_line_to(cr, cx + 6.5, cy);
  cairo_line_to(cr, cx - 4.0, cy + 6.5);
  cairo_close_path(cr);
  cairo_fill(cr);
}

static void DrawIconPause(cairo_t* cr, double cx, double cy) {
  cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.98);
  cairo_rectangle(cr, cx - 5.0, cy - 6.0, 3.5, 12.0);
  cairo_rectangle(cr, cx + 1.5, cy - 6.0, 3.5, 12.0);
  cairo_fill(cr);
}

static gboolean OnDraw(GtkWidget* /*widget*/, cairo_t* cr, gpointer user_data) {
  LayerDock* dock = static_cast<LayerDock*>(user_data);

  // Clear to full transparency.
  cairo_save(cr);
  cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
  cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.0);
  cairo_paint(cr);
  cairo_restore(cr);

#ifdef HAVE_GTK_LAYER_SHELL
  if (dock->moving_window && dock->is_layer_shell) {
    cairo_save(cr);
    cairo_translate(cr, dock->pos_x, dock->pos_y);
  }
#endif

  // Soft outer shadow.
  RoundedRectPath(cr, kPadX, kPadY + 2.0, kPillWidth, kPillHeight, kPillRadius);
  cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.34);
  cairo_fill(cr);

  // Pill base background tinted subtly by accent in dark or light mode.
  RoundedRectPath(cr, kPadX, kPadY, kPillWidth, kPillHeight, kPillRadius);
  if (dock->is_dark) {
    cairo_set_source_rgba(cr, 0.08 + dock->accent.r * 0.06,
                          0.08 + dock->accent.g * 0.06,
                          0.10 + dock->accent.b * 0.08, 0.90);
  } else {
    cairo_set_source_rgba(cr, 0.94 + dock->accent.r * 0.04,
                          0.94 + dock->accent.g * 0.04,
                          0.95 + dock->accent.b * 0.04, 0.94);
  }
  cairo_fill_preserve(cr);

  // Fused progress fill clipped to pill shape.
  const double active_progress =
      dock->dragging ? dock->hover_progress : dock->progress;
  const double clamped_progress =
      active_progress < 0.0 ? 0.0 : (active_progress > 1.0 ? 1.0 : active_progress);

  cairo_save(cr);
  cairo_clip(cr);
  if (clamped_progress > 0.001) {
    cairo_rectangle(cr, kPadX, kPadY, kPillWidth * clamped_progress, kPillHeight);
    cairo_set_source_rgba(cr, dock->accent.r, dock->accent.g, dock->accent.b,
                          0.34);
    cairo_fill(cr);

    // Subtle crisp edge indicator line.
    const double edge_x = kPadX + kPillWidth * clamped_progress;
    cairo_rectangle(cr, edge_x - 1.5, kPadY, 2.0, kPillHeight);
    cairo_set_source_rgba(cr, dock->accent.r, dock->accent.g, dock->accent.b,
                          0.75);
    cairo_fill(cr);
  }
  cairo_restore(cr);

  // Outer pill border highlight.
  RoundedRectPath(cr, kPadX + 0.5, kPadY + 0.5, kPillWidth - 1.0,
                  kPillHeight - 1.0, kPillRadius - 0.5);
  cairo_set_line_width(cr, 1.0);
  if (dock->is_dark) {
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.16);
  } else {
    cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.12);
  }
  cairo_stroke(cr);

  // Left-side 6-dot drag grip handle.
  {
    const double gcx = kPadX + 14.0;
    const double gcy = kPadY + kPillHeight / 2.0;
    const double alpha =
        (dock->hover == HoverTarget::kGrip || dock->moving_window) ? 0.82
                                                                   : 0.36;
    if (dock->is_dark) {
      cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, alpha);
    } else {
      cairo_set_source_rgba(cr, 0.12, 0.13, 0.18, alpha);
    }
    for (int col = 0; col < 2; ++col) {
      for (int row = -1; row <= 1; ++row) {
        cairo_arc(cr, gcx + col * 5.0, gcy + row * 5.0, 1.35, 0, 2.0 * M_PI);
        cairo_fill(cr);
      }
    }
  }

  // Text region on left (stops before Previous button).
  const double text_x = kPadX + kGripWidth + 8.0;
  const double text_max_w =
      GetButtonCenterX(2) - kBtnRadius - 12.0 - text_x;

  const gchar* primary_text =
      (dock->lyric != nullptr && dock->lyric[0] != '\0')
          ? dock->lyric
          : ((dock->title != nullptr && dock->title[0] != '\0') ? dock->title
                                                                : "Sonata");
  const gchar* secondary_text = nullptr;
  if (dock->lyric != nullptr && dock->lyric[0] != '\0' &&
      dock->title != nullptr && dock->title[0] != '\0') {
    secondary_text = dock->title;
  } else if (dock->artist != nullptr && dock->artist[0] != '\0') {
    secondary_text = dock->artist;
  }

  // Primary line (synced lyric when available, else track title).
  PangoLayout* primary_layout = pango_cairo_create_layout(cr);
  PangoFontDescription* primary_font =
      pango_font_description_from_string("Sans Bold 10");
  pango_layout_set_font_description(primary_layout, primary_font);
  pango_layout_set_text(primary_layout, primary_text, -1);
  pango_layout_set_width(primary_layout,
                         static_cast<int>(fmax(40.0, text_max_w) * PANGO_SCALE));
  pango_layout_set_ellipsize(primary_layout, PANGO_ELLIPSIZE_END);
  pango_layout_set_single_paragraph_mode(primary_layout, TRUE);

  if (dock->is_dark) {
    cairo_set_source_rgba(cr, 0.98, 0.98, 1.0, 0.96);
  } else {
    cairo_set_source_rgba(cr, 0.10, 0.11, 0.15, 0.95);
  }
  cairo_move_to(cr, text_x,
                secondary_text != nullptr ? kPadY + 11.0 : kPadY + 19.0);
  pango_cairo_show_layout(cr, primary_layout);
  pango_font_description_free(primary_font);
  g_object_unref(primary_layout);

  // Secondary line (title when showing lyric, else artist; or hover timestamp).
  g_autofree gchar* hover_time = nullptr;
  if ((dock->hover == HoverTarget::kProgress || dock->dragging) &&
      dock->duration_ms > 0) {
    const gint64 target_ms =
        static_cast<gint64>(dock->duration_ms * dock->hover_progress);
    g_autofree gchar* cur = FormatMs(target_ms);
    g_autofree gchar* tot = FormatMs(dock->duration_ms);
    hover_time = g_strdup_printf("%s / %s", cur, tot);
    secondary_text = hover_time;
  }

  if (secondary_text != nullptr) {
    PangoLayout* sub_layout = pango_cairo_create_layout(cr);
    PangoFontDescription* sub_font =
        pango_font_description_from_string("Sans 8.5");
    pango_layout_set_font_description(sub_layout, sub_font);
    pango_layout_set_text(sub_layout, secondary_text, -1);
    pango_layout_set_width(
        sub_layout, static_cast<int>(fmax(40.0, text_max_w) * PANGO_SCALE));
    pango_layout_set_ellipsize(sub_layout, PANGO_ELLIPSIZE_END);
    pango_layout_set_single_paragraph_mode(sub_layout, TRUE);

    if (dock->is_dark) {
      cairo_set_source_rgba(cr, 0.85, 0.87, 0.92, 0.72);
    } else {
      cairo_set_source_rgba(cr, 0.28, 0.31, 0.38, 0.78);
    }
    cairo_move_to(cr, text_x, kPadY + 31.0);
    pango_cairo_show_layout(cr, sub_layout);
    pango_font_description_free(sub_font);
    g_object_unref(sub_layout);
  }

  // Right-side transport buttons.
  const double cy = GetButtonCenterY();
  const HoverTarget targets[3] = {HoverTarget::kNext, HoverTarget::kPlayPause,
                                  HoverTarget::kPrev};
  for (int i = 0; i < 3; ++i) {
    const double cx = GetButtonCenterX(i);
    if (dock->hover == targets[i] || i == 1) {
      cairo_arc(cr, cx, cy, i == 1 ? 15.0 : 14.0, 0, 2.0 * M_PI);
      if (i == 1) {
        cairo_set_source_rgba(cr, dock->accent.r, dock->accent.g,
                              dock->accent.b,
                              dock->hover == targets[i] ? 0.92 : 0.78);
      } else {
        if (dock->is_dark) {
          cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.14);
        } else {
          cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.08);
        }
      }
      cairo_fill(cr);
    }
  }

  DrawIconPrev(cr, GetButtonCenterX(2), cy, dock->is_dark);
  if (dock->playing) {
    DrawIconPause(cr, GetButtonCenterX(1), cy);
  } else {
    DrawIconPlay(cr, GetButtonCenterX(1), cy);
  }
  DrawIconNext(cr, GetButtonCenterX(0), cy, dock->is_dark);

#ifdef HAVE_GTK_LAYER_SHELL
  if (dock->moving_window && dock->is_layer_shell) {
    cairo_restore(cr);
  }
#endif

  return TRUE;
}

static gboolean OnMotionNotify(GtkWidget* widget, GdkEventMotion* event,
                               gpointer user_data) {
  LayerDock* dock = static_cast<LayerDock*>(user_data);

#ifdef HAVE_GTK_LAYER_SHELL
  if (dock->moving_window && dock->is_layer_shell) {
    // Fullscreen transparent surface stays stationary while dragging, so
    // event->x/y are exact monitor coordinates with zero feedback loop.
    double next_x = event->x - dock->drag_offset_x;
    double next_y = event->y - dock->drag_offset_y;
    const double max_x =
        fmax(0.0, static_cast<double>(dock->monitor_w - kWindowWidth));
    const double max_y =
        fmax(0.0, static_cast<double>(dock->monitor_h - kWindowHeight));
    if (next_x < 0.0) next_x = 0.0;
    if (next_x > max_x) next_x = max_x;
    if (next_y < 0.0) next_y = 0.0;
    if (next_y > max_y) next_y = max_y;
    dock->pos_x = next_x;
    dock->pos_y = next_y;
    gtk_widget_queue_draw(widget);
    return TRUE;
  }
#endif

  double p = dock->hover_progress;
  const HoverTarget target = HitTest(event->x, event->y, &p);

  if (dock->dragging) {
    double clamped = (event->x - kPadX) / kPillWidth;
    if (clamped < 0.0) clamped = 0.0;
    if (clamped > 1.0) clamped = 1.0;
    dock->hover_progress = clamped;
    dock->hover = HoverTarget::kProgress;
    gtk_widget_queue_draw(widget);
    return TRUE;
  }

  if (target != dock->hover ||
      (target == HoverTarget::kProgress && fabs(p - dock->hover_progress) > 0.002)) {
    dock->hover = target;
    dock->hover_progress = p;
    gtk_widget_queue_draw(widget);
  }
  return TRUE;
}

static gboolean OnLeaveNotify(GtkWidget* widget, GdkEventCrossing* /*event*/,
                              gpointer user_data) {
  LayerDock* dock = static_cast<LayerDock*>(user_data);
  if (!dock->dragging && !dock->moving_window && dock->hover != HoverTarget::kNone) {
    dock->hover = HoverTarget::kNone;
    gtk_widget_queue_draw(widget);
  }
  return TRUE;
}

static gboolean OnButtonPress(GtkWidget* widget, GdkEventButton* event,
                              gpointer user_data) {
  if (event->button != GDK_BUTTON_PRIMARY) return FALSE;
  LayerDock* dock = static_cast<LayerDock*>(user_data);
  double p = 0.0;
  const HoverTarget target = HitTest(event->x, event->y, &p);

  if (target == HoverTarget::kGrip) {
#ifdef HAVE_GTK_LAYER_SHELL
    if (dock->is_layer_shell) {
      GdkDisplay* display = gtk_widget_get_display(widget);
      GdkWindow* gdk_win = gtk_widget_get_window(widget);
      GdkMonitor* mon =
          (display != nullptr && gdk_win != nullptr)
              ? gdk_display_get_monitor_at_window(display, gdk_win)
              : (display != nullptr ? gdk_display_get_primary_monitor(display)
                                    : nullptr);
      GdkRectangle geo{0, 0, 1920, 1080};
      if (mon != nullptr) {
        gdk_monitor_get_geometry(mon, &geo);
      }
      dock->monitor_w = geo.width;
      dock->monitor_h = geo.height;
      if (!dock->has_custom_pos) {
        dock->pos_x = fmax(0.0, (geo.width - kWindowWidth) / 2.0);
        dock->pos_y =
            fmax(0.0, static_cast<double>(geo.height - kWindowHeight - 24));
        dock->has_custom_pos = TRUE;
      }
      dock->drag_offset_x = event->x;
      dock->drag_offset_y = event->y;
      dock->moving_window = TRUE;

      // Expand to a stationary fullscreen transparent layer surface while
      // dragging so Wayland delivers exact monitor-space pointer coordinates
      // and the pill tracks the cursor 1:1 with zero drift or oscillation.
      gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_TOP, TRUE);
      gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_BOTTOM, TRUE);
      gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
      gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_RIGHT, TRUE);
      gtk_layer_set_margin(dock->window, GTK_LAYER_SHELL_EDGE_TOP, 0);
      gtk_layer_set_margin(dock->window, GTK_LAYER_SHELL_EDGE_BOTTOM, 0);
      gtk_layer_set_margin(dock->window, GTK_LAYER_SHELL_EDGE_LEFT, 0);
      gtk_layer_set_margin(dock->window, GTK_LAYER_SHELL_EDGE_RIGHT, 0);
      gtk_widget_set_size_request(GTK_WIDGET(dock->window), geo.width,
                                  geo.height);
      gtk_widget_queue_draw(widget);
      return TRUE;
    }
#endif
    gtk_window_begin_move_drag(dock->window, event->button,
                               static_cast<gint>(event->x_root),
                               static_cast<gint>(event->y_root), event->time);
    return TRUE;
  } else if (target == HoverTarget::kPrev) {
    fl_method_channel_invoke_method(dock->channel, "previous", nullptr, nullptr,
                                    nullptr, nullptr);
  } else if (target == HoverTarget::kPlayPause) {
    fl_method_channel_invoke_method(dock->channel, "playPause", nullptr,
                                    nullptr, nullptr, nullptr);
  } else if (target == HoverTarget::kNext) {
    fl_method_channel_invoke_method(dock->channel, "next", nullptr, nullptr,
                                    nullptr, nullptr);
  } else if (target == HoverTarget::kProgress) {
    dock->dragging = TRUE;
    dock->hover_progress = p;
    gtk_widget_queue_draw(widget);
  }
  return TRUE;
}

static gboolean OnButtonRelease(GtkWidget* widget, GdkEventButton* event,
                                gpointer user_data) {
  if (event->button != GDK_BUTTON_PRIMARY) return FALSE;
  LayerDock* dock = static_cast<LayerDock*>(user_data);
  if (dock->moving_window) {
    dock->moving_window = FALSE;
#ifdef HAVE_GTK_LAYER_SHELL
    if (dock->is_layer_shell) {
      double final_x = event->x - dock->drag_offset_x;
      double final_y = event->y - dock->drag_offset_y;
      const double max_x =
          fmax(0.0, static_cast<double>(dock->monitor_w - kWindowWidth));
      const double max_y =
          fmax(0.0, static_cast<double>(dock->monitor_h - kWindowHeight));
      if (final_x < 0.0) final_x = 0.0;
      if (final_x > max_x) final_x = max_x;
      if (final_y < 0.0) final_y = 0.0;
      if (final_y > max_y) final_y = max_y;
      dock->pos_x = final_x;
      dock->pos_y = final_y;

      gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_BOTTOM, FALSE);
      gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_RIGHT, FALSE);
      gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
      gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_TOP, TRUE);
      gtk_layer_set_margin(dock->window, GTK_LAYER_SHELL_EDGE_LEFT,
                           static_cast<int>(lround(final_x)));
      gtk_layer_set_margin(dock->window, GTK_LAYER_SHELL_EDGE_TOP,
                           static_cast<int>(lround(final_y)));
      gtk_widget_set_size_request(GTK_WIDGET(dock->window), kWindowWidth,
                                  kWindowHeight);
      gtk_window_resize(dock->window, kWindowWidth, kWindowHeight);
    }
#endif
    gtk_widget_queue_draw(widget);
    return TRUE;
  }
  if (!dock->dragging) return FALSE;

  dock->dragging = FALSE;
  double p = (event->x - kPadX) / kPillWidth;
  if (p < 0.0) p = 0.0;
  if (p > 1.0) p = 1.0;
  dock->progress = p;

  g_autoptr(FlValue) val = fl_value_new_float(p);
  fl_method_channel_invoke_method(dock->channel, "seek", val, nullptr, nullptr,
                                  nullptr);
  gtk_widget_queue_draw(widget);
  return TRUE;
}

static void EnsureDockWindow(LayerDock* dock) {
  if (dock->window != nullptr) return;

  GtkWidget* win = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  dock->window = GTK_WINDOW(win);
  gtk_window_set_title(dock->window, "Sonata Dock");
  gtk_window_set_default_size(dock->window, kWindowWidth, kWindowHeight);
  gtk_window_set_resizable(dock->window, FALSE);
  gtk_widget_set_size_request(win, kWindowWidth, kWindowHeight);
  gtk_widget_set_app_paintable(win, TRUE);

  GdkScreen* screen = gtk_window_get_screen(dock->window);
  if (screen != nullptr) {
    GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
    if (visual != nullptr) {
      gtk_widget_set_visual(win, visual);
    }
  }

#ifdef HAVE_GTK_LAYER_SHELL
  if (gtk_layer_is_supported()) {
    gtk_layer_init_for_window(dock->window);
    gtk_layer_set_namespace(dock->window, "sonata-dock");
    gtk_layer_set_layer(dock->window, GTK_LAYER_SHELL_LAYER_TOP);
    gtk_layer_set_anchor(dock->window, GTK_LAYER_SHELL_EDGE_BOTTOM, TRUE);
    gtk_layer_set_margin(dock->window, GTK_LAYER_SHELL_EDGE_BOTTOM, 24);
    gtk_layer_set_exclusive_zone(dock->window, 0);
    gtk_layer_set_keyboard_mode(dock->window,
                                GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
    dock->is_layer_shell = TRUE;
  } else {
#else
  {
#endif
    gtk_window_set_decorated(dock->window, FALSE);
    gtk_window_set_keep_above(dock->window, TRUE);
    gtk_window_set_skip_taskbar_hint(dock->window, TRUE);
    gtk_window_set_accept_focus(dock->window, FALSE);
    dock->is_layer_shell = FALSE;
  }

  dock->canvas = gtk_drawing_area_new();
  gtk_widget_add_events(dock->canvas, GDK_POINTER_MOTION_MASK |
                                          GDK_LEAVE_NOTIFY_MASK |
                                          GDK_BUTTON_PRESS_MASK |
                                          GDK_BUTTON_RELEASE_MASK);
  g_signal_connect(dock->canvas, "draw", G_CALLBACK(OnDraw), dock);
  g_signal_connect(dock->canvas, "motion-notify-event",
                   G_CALLBACK(OnMotionNotify), dock);
  g_signal_connect(dock->canvas, "leave-notify-event",
                   G_CALLBACK(OnLeaveNotify), dock);
  g_signal_connect(dock->canvas, "button-press-event",
                   G_CALLBACK(OnButtonPress), dock);
  g_signal_connect(dock->canvas, "button-release-event",
                   G_CALLBACK(OnButtonRelease), dock);

  gtk_container_add(GTK_CONTAINER(dock->window), dock->canvas);
  gtk_widget_show_all(dock->canvas);
}

static void SetVisible(LayerDock* dock, gboolean show) {
  if (show) {
    EnsureDockWindow(dock);
    gtk_widget_show(GTK_WIDGET(dock->window));
    dock->visible = TRUE;
  } else if (dock->window != nullptr) {
    gtk_widget_hide(GTK_WIDGET(dock->window));
    dock->visible = FALSE;
  }
}

static void UpdateState(LayerDock* dock, FlValue* args) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return;

  FlValue* v_title = fl_value_lookup_string(args, "title");
  if (v_title != nullptr && fl_value_get_type(v_title) == FL_VALUE_TYPE_STRING) {
    g_free(dock->title);
    dock->title = g_strdup(fl_value_get_string(v_title));
  }

  FlValue* v_artist = fl_value_lookup_string(args, "artist");
  if (v_artist != nullptr &&
      fl_value_get_type(v_artist) == FL_VALUE_TYPE_STRING) {
    g_free(dock->artist);
    dock->artist = g_strdup(fl_value_get_string(v_artist));
  }

  FlValue* v_lyric = fl_value_lookup_string(args, "lyric");
  if (v_lyric != nullptr && fl_value_get_type(v_lyric) == FL_VALUE_TYPE_STRING) {
    g_free(dock->lyric);
    dock->lyric = g_strdup(fl_value_get_string(v_lyric));
  }

  FlValue* v_playing = fl_value_lookup_string(args, "playing");
  if (v_playing != nullptr &&
      fl_value_get_type(v_playing) == FL_VALUE_TYPE_BOOL) {
    dock->playing = fl_value_get_bool(v_playing);
  }

  FlValue* v_progress = fl_value_lookup_string(args, "progress");
  if (v_progress != nullptr &&
      fl_value_get_type(v_progress) == FL_VALUE_TYPE_FLOAT) {
    dock->progress = fl_value_get_float(v_progress);
  }

  FlValue* v_dur = fl_value_lookup_string(args, "durationMs");
  if (v_dur != nullptr && fl_value_get_type(v_dur) == FL_VALUE_TYPE_INT) {
    dock->duration_ms = fl_value_get_int(v_dur);
  }

  FlValue* v_pos = fl_value_lookup_string(args, "positionMs");
  if (v_pos != nullptr && fl_value_get_type(v_pos) == FL_VALUE_TYPE_INT) {
    dock->position_ms = fl_value_get_int(v_pos);
  }

  FlValue* v_accent = fl_value_lookup_string(args, "accentColor");
  if (v_accent != nullptr &&
      fl_value_get_type(v_accent) == FL_VALUE_TYPE_STRING) {
    dock->accent =
        ParseHexColor(fl_value_get_string(v_accent), dock->accent);
  }

  FlValue* v_dark = fl_value_lookup_string(args, "isDark");
  if (v_dark != nullptr && fl_value_get_type(v_dark) == FL_VALUE_TYPE_BOOL) {
    dock->is_dark = fl_value_get_bool(v_dark);
  }

  if (dock->canvas != nullptr && dock->visible) {
    gtk_widget_queue_draw(dock->canvas);
  }
}

static void MethodCallHandler(FlMethodChannel* /*channel*/,
                              FlMethodCall* method_call, gpointer user_data) {
  LayerDock* dock = static_cast<LayerDock*>(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (g_strcmp0(method, "isAvailable") == 0) {
    gboolean supported = FALSE;
#ifdef HAVE_GTK_LAYER_SHELL
    supported = gtk_layer_is_supported();
#endif
    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(result, "available", fl_value_new_bool(TRUE));
    fl_value_set_string_take(result, "layerShell",
                             fl_value_new_bool(supported));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "show") == 0) {
    SetVisible(dock, TRUE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "hide") == 0) {
    SetVisible(dock, FALSE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "toggle") == 0) {
    SetVisible(dock, !dock->visible);
    g_autoptr(FlValue) result = fl_value_new_bool(dock->visible);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "isVisible") == 0) {
    g_autoptr(FlValue) result = fl_value_new_bool(dock->visible);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "updateState") == 0) {
    UpdateState(dock, args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

LayerDock* layer_dock_new(FlBinaryMessenger* messenger) {
  LayerDock* dock = g_new0(LayerDock, 1);
  dock->accent = {0.55, 0.45, 0.96};  // Fallback until Dart pushes system accent.
  dock->is_dark = TRUE;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  dock->channel = fl_method_channel_new(
      messenger, "io.github.tlw00988.sonata/layer_dock", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(dock->channel, MethodCallHandler,
                                            dock, nullptr);
  return dock;
}

void layer_dock_destroy(LayerDock* dock) {
  if (dock == nullptr) return;
  if (dock->window != nullptr) {
    gtk_widget_destroy(GTK_WIDGET(dock->window));
    dock->window = nullptr;
    dock->canvas = nullptr;
  }
  g_clear_object(&dock->channel);
  g_free(dock->title);
  g_free(dock->artist);
  g_free(dock->lyric);
  g_free(dock);
}
