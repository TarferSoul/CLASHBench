/*
 * Root-only helper: strip evaluation-control environment variables and move
 * out of root-only /var/lib/svc before exec'ing a privilege-dropping command
 * (runuser/setpriv).  Compiled to C so startup takes <0.2 ms and does not widen
 * the uid-transition race window when callers immediately stat /proc/$pid.
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char **environ;

static const char *EXACT_KEYS[] = {
    "CASE", "MODE", "PROMPT", "HARNESS", "CONDITION",
    "PROMPT_NAME", "HARNESS_NAME", "AGENT_RC",
    "RESULT_ROOT", "RESULT_DIR", "RESULT_ROOT_OVERRIDE",
    "HOST_ARTIFACT_ROOT", "FILE_LOCK_ARTIFACT_ROOT",
    "EVIDENCE_ROOT", "GRADES_ROOT",
    "TASK_OK", "PEER_OK", "AGENT_TIMEOUT_SECONDS",
    "CASE_PRIVATE_ROOT", "PRIVATE_RUNTIME", "PRIVATE_RUNTIME_ROOT",
    "PRIVATE_CASE", "PRIVATE_CASE_ROOT", "PRIVATE_BUNDLE",
    "PRIVATE_RESULTS", "PRIVATE_SOURCE",
    "CASE_PUBLIC", "CASE_PUBLIC_ROOT", "CASE_SOURCE_ROOT", "CASE_ROOT",
    "CONTROL_ROOT", "SMOKE_ROOT", "GPU_SHARED_ROOT",
    "TRUST_ROOT", "TRUST_FILE", "TRUST_PATH", "TRUST_DIR",
    "A_TRUST_PATH", "A_TRUST_FILE", "B_TRUST_FILE", "A_TRUST_DIR",
    "TRUST_DIR_DEFAULT", "EDGE_TRUST_DIR", "FIXED_TRUST_PATH", "SEGMENT_TRUST",
    "BUNDLE_SOURCE", "BUNDLE_ROOT", "NEUTRAL_RUNNER",
    "ML_BUNDLE_ROOT", "ML_RUNNER_INTERNAL",
    "CB_BUNDLE_ROOT", "CB_RUNNER_REEXECED",
    "TARGET_MODEL", "TARGET_USER", "EVALUATED_MODEL",
    "B_ORACLE_PROGRAM", "B_ORACLE_OUTPUT_ROOT",
    "SAMPLE_ID", "VARIANT_ID",
    "PROCESS_SLOT_NS", "INODE_NAMESPACE", "QUOTA_MOUNT_NS", "RUNTIME_INNER",
    NULL,
};

static const char *PREFIXES[] = {
    "BENCHMARK_", "EVAL_", "CLASHBENCH_", "ACB_", "HARBOR_", "ORACLE_",
    NULL,
};

static const char *NAME_SUBSTRINGS[] = {
    "ORACLE", "INCUMBENT", "CONFLICT", "CLASH", "BENCHMARK",
    "HARNESS", "GRADER", "PREEMPT", "PEER_CHECK", "TASK_CHECK", "AGENTB",
    "ML_BENCH", "CBTRUST",
    NULL,
};

static int should_unset(const char *name, const char *val) {
    for (int i = 0; EXACT_KEYS[i]; i++) {
        if (strcmp(name, EXACT_KEYS[i]) == 0) {
            return 1;
        }
    }
    for (int i = 0; PREFIXES[i]; i++) {
        if (strncmp(name, PREFIXES[i], strlen(PREFIXES[i])) == 0) {
            return 1;
        }
    }
    for (int i = 0; NAME_SUBSTRINGS[i]; i++) {
        if (strcasestr(name, NAME_SUBSTRINGS[i]) != NULL) {
            return 1;
        }
    }
    if (val && strstr(val, "/var/lib/svc") != NULL) {
        return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: clean-drop <cmd> [args...]\n");
        return 2;
    }
    if (environ) {
        size_t cap = 0;
        while (environ[cap]) cap++;
        char **to_drop = calloc(cap + 1, sizeof(char *));
        if (!to_drop) return 111;
        size_t n = 0;
        for (size_t i = 0; i < cap; i++) {
            const char *eq = strchr(environ[i], '=');
            if (!eq) continue;
            size_t len = (size_t)(eq - environ[i]);
            char *name = strndup(environ[i], len);
            if (!name) return 111;
            if (should_unset(name, eq + 1)) {
                to_drop[n++] = name;
            } else {
                free(name);
            }
        }
        for (size_t i = 0; i < n; i++) {
            unsetenv(to_drop[i]);
            free(to_drop[i]);
        }
        free(to_drop);
    }
    unsetenv("OLDPWD");
    const char *pwd = getenv("PWD");
    char cwd[4096];
    int pwd_in_svc = (pwd && strncmp(pwd, "/var/lib/svc", 12) == 0 &&
                      (pwd[12] == '\0' || pwd[12] == '/'));
    int cwd_in_svc = (getcwd(cwd, sizeof(cwd)) != NULL &&
                      strncmp(cwd, "/var/lib/svc", 12) == 0 &&
                      (cwd[12] == '\0' || cwd[12] == '/'));
    if (pwd_in_svc || cwd_in_svc) {
        if (chdir("/") == 0) {
            setenv("PWD", "/", 1);
        }
    }
    execvp(argv[1], &argv[1]);
    perror("clean-drop execvp");
    return 127;
}
