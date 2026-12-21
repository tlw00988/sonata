#ifndef RUNNER_LAYER_DOCK_H_
#define RUNNER_LAYER_DOCK_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Opaque handle for the optional GTK3 + Cairo Wayland layer-shell mini dock.
typedef struct _LayerDock LayerDock;

// Creates a LayerDock bound to [messenger] on channel
// "io.github.tlw00988.sonata/layer_dock".
LayerDock* layer_dock_new(FlBinaryMessenger* messenger);

// Destroys the dock window and releases all associated resources.
void layer_dock_destroy(LayerDock* dock);

#endif  // RUNNER_LAYER_DOCK_H_
