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
  }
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
  if (focused) gtk_widget_grab_focus(focused);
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
