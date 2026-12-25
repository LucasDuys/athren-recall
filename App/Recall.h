typedef struct RecallEngine RecallEngine;
int recall_declines_context(const char *prompt);
int recall_recovery_url(const char *url);
int recall_sensitive_visual(const char *labels);
int recall_secret_value(const char *text);
int recall_secret_link(const char *link);
int recall_private_window(const char *label);
int recall_money_host(const char *host);
// Mode 0 writer, 1 read-only, 2 read-only agent with restricted opt-in counters.
RecallEngine *recall_open(const char *path, const char *key, int read_only, char **error);
char *recall_call(const RecallEngine *, const char *json);
void recall_free(char *);
void recall_close(RecallEngine *);
