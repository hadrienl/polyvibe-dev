// The window's questions on Linux (#493, #494): a modal `GtkMessageDialog`, which has room for the
// box "Don't ask again" that `GtkAlertDialog` has not. Deprecated since GTK 4.10, and there for the
// whole of GTK 4.
#define GDK_DISABLE_DEPRECATION_WARNINGS
#include "CSidebarGtk.h"

#include <gtk/gtk.h>

typedef struct {
  void (*answered)(void *, int, int);
  void *context;
  void (*release)(void *);
  GtkWidget *check;
  int cancel;
} Question;

static void question_free(gpointer data) {
  Question *question = data;
  if (question->release) question->release(question->context);
  g_free(question);
}

static void on_response(GtkDialog *dialog, int response, gpointer data) {
  Question *question = data;
  // Escape, or the window's own close.
  int answer = response >= 0 ? response : question->cancel;
  int checked =
      question->check && gtk_check_button_get_active(GTK_CHECK_BUTTON(question->check));
  void (*answered)(void *, int, int) = question->answered;
  // Once: closing the dialog must not answer again. Its data is freed with it, after the answer.
  question->answered = NULL;
  if (!answered) return;
  g_object_ref(dialog);
  gtk_window_destroy(GTK_WINDOW(dialog));
  answered(question->context, answer, checked);
  g_object_unref(dialog);
}

void *polyvibe_question_show(void *window, const char *title, const char *message,
                             const char *const *answers, size_t count, int default_answer,
                             int cancel_answer, const char *check,
                             void (*answered)(void *, int, int), void *context,
                             void (*release)(void *)) {
  Question *question = g_new0(Question, 1);
  question->answered = answered;
  question->context = context;
  question->release = release;
  question->cancel = cancel_answer;
  GtkWidget *dialog =
      gtk_message_dialog_new(GTK_WINDOW(window), GTK_DIALOG_MODAL | GTK_DIALOG_DESTROY_WITH_PARENT,
                             GTK_MESSAGE_QUESTION, GTK_BUTTONS_NONE, "%s", title);
  if (message && g_utf8_strlen(message, -1) > 800) {
    // The report of a batch can be longer than the screen: it scrolls, the answers stay in reach.
    GtkWidget *label = gtk_label_new(message);
    gtk_label_set_wrap(GTK_LABEL(label), TRUE);
    gtk_label_set_xalign(GTK_LABEL(label), 0);
    GtkWidget *scroll = gtk_scrolled_window_new();
    gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(scroll), GTK_POLICY_NEVER,
                                   GTK_POLICY_AUTOMATIC);
    gtk_scrolled_window_set_min_content_height(GTK_SCROLLED_WINDOW(scroll), 320);
    gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), label);
    gtk_box_append(GTK_BOX(gtk_message_dialog_get_message_area(GTK_MESSAGE_DIALOG(dialog))),
                   scroll);
  } else if (message && *message) {
    gtk_message_dialog_format_secondary_text(GTK_MESSAGE_DIALOG(dialog), "%s", message);
    // Under a title in the middle, its lines are too.
    GtkWidget *area = gtk_message_dialog_get_message_area(GTK_MESSAGE_DIALOG(dialog));
    for (GtkWidget *line = gtk_widget_get_first_child(area); line;
         line = gtk_widget_get_next_sibling(line)) {
      if (!GTK_IS_LABEL(line)) continue;
      gtk_label_set_justify(GTK_LABEL(line), GTK_JUSTIFY_CENTER);
      gtk_label_set_xalign(GTK_LABEL(line), 0.5);
    }
  }
  // GTK's own title bar, as the other windows': one drawn by the window manager would not follow the
  // application's theme. Without words, or it would say the application's name over the question.
  GtkWidget *bar = gtk_header_bar_new();
  gtk_header_bar_set_title_widget(GTK_HEADER_BAR(bar), gtk_label_new(NULL));
  gtk_widget_add_css_class(bar, "polyvibe-plain");
  gtk_window_set_titlebar(GTK_WINDOW(dialog), bar);
  if (check) {
    question->check = gtk_check_button_new_with_label(check);
    gtk_widget_set_halign(question->check, GTK_ALIGN_CENTER);
    gtk_box_append(GTK_BOX(gtk_message_dialog_get_message_area(GTK_MESSAGE_DIALOG(dialog))),
                   question->check);
  }
  // GNOME reads its dialogs from the answer that leaves to the one that goes on.
  for (size_t index = count; index > 0; index--) {
    gtk_dialog_add_button(GTK_DIALOG(dialog), answers[index - 1], (int)index - 1);
  }
  gtk_dialog_set_default_response(GTK_DIALOG(dialog), default_answer);
  GtkWidget *focused = gtk_dialog_get_widget_for_response(GTK_DIALOG(dialog), default_answer);
  if (focused) {
    gtk_widget_grab_focus(focused);
    // GNOME colours the answer it proposes, never the one that leaves.
    if (default_answer != cancel_answer) gtk_widget_add_css_class(focused, "suggested-action");
    // GTK's own theme lays the answers edge to edge, with lines between them which the
    // application's sheet takes away: they touched each other and the window.
    GtkWidget *area = gtk_widget_get_parent(focused);
    if (GTK_IS_BOX(area)) {
      gtk_box_set_spacing(GTK_BOX(area), 12);
      gtk_widget_set_margin_top(area, 12);
      gtk_widget_set_margin_bottom(area, 24);
      gtk_widget_set_margin_start(area, 24);
      gtk_widget_set_margin_end(area, 24);
      // Too long for one line, they are one under the other, as GNOME's own dialogs lay them: the
      // answer it proposes first, the one that leaves last.
      int natural = 0;
      gtk_widget_measure(area, GTK_ORIENTATION_HORIZONTAL, -1, NULL, &natural, NULL, NULL);
      if (natural > 720) {
        gtk_orientable_set_orientation(GTK_ORIENTABLE(area), GTK_ORIENTATION_VERTICAL);
        for (GtkWidget *last = NULL, *next = gtk_widget_get_last_child(area);
             next && next != last; next = gtk_widget_get_last_child(area)) {
          gtk_box_reorder_child_after(GTK_BOX(area), next, last);
          last = next;
        }
      }
    }
  }
  g_object_set_data_full(G_OBJECT(dialog), "polyvibe-question", question, question_free);
  g_signal_connect(dialog, "response", G_CALLBACK(on_response), question);
  gtk_window_present(GTK_WINDOW(dialog));
  return dialog;
}

void polyvibe_question_close(void *dialog) {
  Question *question = g_object_get_data(G_OBJECT(dialog), "polyvibe-question");
  if (!question || !question->answered) return;
  question->answered = NULL;
  gtk_window_destroy(GTK_WINDOW(dialog));
}
