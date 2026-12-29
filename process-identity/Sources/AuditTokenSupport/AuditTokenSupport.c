#include "AuditTokenSupport.h"
#include <bsm/libbsm.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/task_info.h>
#include <string.h>

size_t oc_audit_token_size(void) { return sizeof(audit_token_t); }

int oc_audit_token_summary(const void *bytes, size_t count, OC_AuditTokenSummary *summary) {
    if (!bytes || !summary || count != sizeof(audit_token_t)) return -1;
    audit_token_t token;
    memcpy(&token, bytes, sizeof token);
    summary->pid = audit_token_to_pid(token);
    summary->pid_version = (uint32_t)audit_token_to_pidversion(token);
    summary->effective_uid = audit_token_to_euid(token);
    summary->real_uid = audit_token_to_ruid(token);
    summary->audit_uid = audit_token_to_auid(token);
    summary->audit_session = audit_token_to_asid(token);
    return 0;
}

int oc_executable_path_for_audit_token(const void *bytes, size_t count, char *buffer, uint32_t size) {
    if (!bytes || !buffer || size == 0 || count != sizeof(audit_token_t)) return -1;
    audit_token_t token;
    memcpy(&token, bytes, sizeof token);
    int length = proc_pidpath_audittoken(&token, buffer, size);
    return length > 0 ? length : -1;
}

// In libSystem but without a public header (xnu bsd/sys/codesign.h). The kernel answers ESRCH unless the running process has
// both the pid and the pid version of the token.
extern int csops_audittoken(pid_t pid, unsigned int ops, void *useraddr, size_t usersize, audit_token_t *token);
#define OC_CS_OPS_STATUS 0

int oc_code_status_for_audit_token(const void *bytes, size_t count, uint32_t *status) {
    if (!bytes || !status || count != sizeof(audit_token_t)) return -1;
    audit_token_t token;
    memcpy(&token, bytes, sizeof token);
    pid_t pid = audit_token_to_pid(token);
    if (pid <= 0) return -1; // 0 would mean ourselves
    return csops_audittoken(pid, OC_CS_OPS_STATUS, status, sizeof *status, &token) == 0 ? 0 : -1;
}

int oc_copy_self_audit_token(void *bytes, size_t count) {
    if (!bytes || count != sizeof(audit_token_t)) return KERN_INVALID_ARGUMENT;
    audit_token_t token;
    mach_msg_type_number_t info_count = TASK_AUDIT_TOKEN_COUNT;
    kern_return_t result = task_info(mach_task_self(), TASK_AUDIT_TOKEN,
                                    (task_info_t)&token, &info_count);
    if (result == KERN_SUCCESS) memcpy(bytes, &token, sizeof token);
    return result;
}

typedef pid_t (*oc_responsibility_fn)(pid_t);
static oc_responsibility_fn oc_responsibility;

int32_t oc_responsible_pid_for_pid(int32_t pid) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ oc_responsibility = (oc_responsibility_fn)dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid"); });
    if (!oc_responsibility || pid <= 0) return -1;
    pid_t result = oc_responsibility(pid);
    return result > 0 ? (int32_t)result : -1;
}

int oc_audit_token_for_pid(int32_t pid, void *bytes, size_t count) {
    if (!bytes || pid <= 0 || count != sizeof(audit_token_t)) return KERN_INVALID_ARGUMENT;
    mach_port_t name = MACH_PORT_NULL;
    kern_return_t result = task_name_for_pid(mach_task_self(), pid, &name);
    if (result != KERN_SUCCESS) return result;
    audit_token_t token;
    mach_msg_type_number_t info_count = TASK_AUDIT_TOKEN_COUNT;
    result = task_info(name, TASK_AUDIT_TOKEN, (task_info_t)&token, &info_count);
    mach_port_deallocate(mach_task_self(), name);
    if (result == KERN_SUCCESS) memcpy(bytes, &token, sizeof token);
    return result;
}

int oc_process_start_micros(int32_t pid, uint64_t *micros) {
    if (!micros || pid <= 0) return -1;
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info || info.pbi_pid != (uint32_t)pid) return -1;
    *micros = info.pbi_start_tvsec * 1000000ull + info.pbi_start_tvusec;
    return 0;
}

// SecCode.h explicitly permits a dynamic SecCode for this API, but its C typedef is
// SecStaticCodeRef. Perform that documented bridge here rather than unsafeBitCast in Swift.
OSStatus oc_copy_dynamic_signing_information(SecCodeRef code, SecCSFlags flags,
                                            CFDictionaryRef *information) {
    return SecCodeCopySigningInformation((SecStaticCodeRef)code, flags, information);
}
