#ifndef AUDIT_TOKEN_SUPPORT_H
#define AUDIT_TOKEN_SUPPORT_H
#include <stddef.h>
#include <stdint.h>
#include <Security/SecCode.h>

typedef struct {
    int32_t pid;
    uint32_t pid_version;
    uint32_t effective_uid;
    uint32_t real_uid;
    uint32_t audit_uid;
    uint32_t audit_session;
} OC_AuditTokenSummary;

size_t oc_audit_token_size(void);
int oc_audit_token_summary(const void * _Nullable bytes, size_t count, OC_AuditTokenSummary * _Nullable summary);
int oc_copy_self_audit_token(void * _Nullable bytes, size_t count);
/// Kernel executable path of exactly the process named by the audit token (pid and pid version), or -1.
/// Works when Security cannot read the file (for example a privacy-protected folder); proves no signature.
int oc_executable_path_for_audit_token(const void * _Nullable bytes, size_t count, char * _Nullable buffer, uint32_t size);
/// The kernel's code signing flags (CS_VALID and others) of exactly the process named by the audit token (pid and pid version). 0, or -1 when
/// that process is gone.
int oc_code_status_for_audit_token(const void * _Nullable bytes, size_t count, uint32_t * _Nullable status);
/// Responsible pid for `pid` via libsystem's private responsibility_get_pid_responsible_for_pid (dlsym at first use), or -1
/// when the symbol is missing or the call fails.
int32_t oc_responsible_pid_for_pid(int32_t pid);
/// Audit token of the process behind `pid` through a task name port (root needs no entitlement). The token comes from the
/// kernel for exactly the task that port names, so it carries that instance's pid version. Returns a kern_return_t.
int oc_audit_token_for_pid(int32_t pid, void * _Nullable bytes, size_t count);
/// Process start time in microseconds since the epoch from proc_pidinfo(PROC_PIDTBSDINFO), or -1.
int oc_process_start_micros(int32_t pid, uint64_t * _Nullable micros);
OSStatus oc_copy_dynamic_signing_information(SecCodeRef _Nonnull code, SecCSFlags flags,
    CFDictionaryRef _Nullable * _Nonnull CF_RETURNS_RETAINED information);
#endif
