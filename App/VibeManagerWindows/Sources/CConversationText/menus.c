#include "CConversationText.h"

#include <gtk/gtk.h>

static GtkWidget *first_label(GtkWidget *widget) {
  if (GTK_IS_LABEL(widget)) return widget;
  for (GtkWidget *child = gtk_widget_get_first_child(widget); child != NULL;
       child = gtk_widget_get_next_sibling(child)) {
    GtkWidget *label = first_label(child);
    if (label != NULL) return label;
  }
  return NULL;
}

static void name_entries(GtkWidget *widget) {
  // GTK's own entry, which it does not declare.
  if (g_str_equal(G_OBJECT_TYPE_NAME(widget), "GtkModelButton")) {
    GtkWidget *label = first_label(widget);
    const char *words = label != NULL ? gtk_label_get_text(GTK_LABEL(label)) : "";
    if (*words != '\0') {
      gtk_accessible_reset_relation(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_RELATION_LABELLED_BY);
      gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_LABEL, words,
                                     -1);
    }
  }
  for (GtkWidget *child = gtk_widget_get_first_child(widget); child != NULL;
       child = gtk_widget_get_next_sibling(child))
    name_entries(child);
}

// GTK says again what labels an entry when the entry changes: named each time the menu opens.
static void menu_mapped(GtkWidget *menu) {
  name_entries(menu);
  g_signal_chain_from_overridden_handler(menu);
}

void polyvibe_menus_name_entries(void) {
  static gboolean done = FALSE;
  if (done) return;
  done = TRUE;
  gpointer class = g_type_class_ref(GTK_TYPE_POPOVER_MENU);
  g_signal_override_class_handler("map", GTK_TYPE_POPOVER_MENU, G_CALLBACK(menu_mapped));
  g_type_class_unref(class);
}
