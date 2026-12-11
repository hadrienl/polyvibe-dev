// A widget's accessible name, which Swift cannot set: GTK takes it as C varargs (#493).
#include <gtk/gtk.h>

#include "CTerminalAccessible.h"

void polyvibe_widget_set_accessible_label(void *widget, const char *label) {
  gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_LABEL, label, -1);
}
