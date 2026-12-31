# Audit-token process identity boundary

This Swift package supplies the identity step between a macOS NetworkExtension flow and the PolicyCore evaluator. It uses the installed Apple Security framework and libbsm APIs. It does not read a keychain, attach a debugger, launch a target app, alter permissions, or activate a filter.

## Public API

```swift
import ProcessIdentityBoundary

// token must come from NEFilterFlow or authenticated Mach/XPC message metadata.
let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
```

`AuditProcessIdentity.currentProcessAuditToken()` obtains only the caller's own kernel token using `task_info(mach_task_self(), TASK_AUDIT_TOKEN, ...)`. `inspectToken` parses a token using libbsm accessors without claiming it is authentic.

The resolved result provides PID, PID version, effective UID, real UID, audit UID, audit session, a full-token process-instance key, optional executable path, signing identifier, team identifier, code-directory hash, dynamic code status, validity results, timestamp and limitations. Missing values stay optional. There is no placeholder path, UID zero substitution or PID-only fallback.

## Why the audit token matters

Resolution passes the entire token as `kSecGuestAttributeAudit` to `SecCodeCopyGuestWithAttributes`, with the system root of trust as the host. A token with the same PID but a mismatched PID version is rejected by Security in the negative test. This prevents the adapter from silently attributing a recycled PID to a different process.

The Security API does not authenticate the source of a caller-provided `Data`. The provider must obtain tokens directly from `NEFilterFlow.sourceAppAuditToken` / `sourceProcessAuditToken` or authenticated local-message metadata. Never accept a token, executable path, UID or signature claim from an arbitrary UI message as authenticated identity. `instanceID` is a grouping key, not an authorization credential.

If the app and creating helper tokens differ, call the resolver separately for each. Retain both roles. Tokens describe credentials at acquisition; process execution, credentials and lifetime can change after a snapshot. Do not use the returned PID for a later privileged action without rechecking an appropriate authenticated identity.

## Remembering a running program

The service asks through `RememberingIdentityResolver`. It keeps the answer of a signature that passed for at most a minute, for exactly one process instance (the full token). Each time it is asked, the kernel first has to confirm that this instance still runs, that its code is still valid, that no code flag changed and that the executable is at the same path (`csops_audittoken` and `proc_pidpath_audittoken`; neither reads a file). Otherwise the full check runs again.

## Validity is separate from trust

`SecCodeCheckValidity` runs on the dynamic SecCode before and after obtaining signing metadata. Its OSStatus is retained. Known signature-integrity failures are labeled invalid, an explicit unsigned error is labeled unsigned, and unclassified failures stay unknown.

A success establishes the API's dynamic identity validity checks. It does not establish a policy's trusted developer, notarization, certificate reputation or application safety. `developerTrust` is a second question, asked of the same running code: does the certificate chain lead to Apple (`anchor apple generic`: Apple's own code, the App Store and developers Apple issued a certificate to)? It is `trusted` or `untrusted`, and stays `notEvaluated` when the check could not be made. Unsigned, ad hoc and self-signed code is `untrusted`, and a team identifier in such a signature is only a claim. The service passes the answer to PolicyCore as `signatureTrusted`, which a rule with a developer team requires.

`SecCodeCopySigningInformation` can supply partial disk metadata even when validation fails. The result retains those observations but marks `metadataValidatedAgainstRunningCode` false. Such metadata must not satisfy a signature-based allow rule. Path alone also must not override failed identity checks.

## Implementation notes

The module uses public APIs and links libbsm plus Security. It reads the token through the libbsm accessors, never by its internal layout. A small C shim passes the dynamic `SecCode` to `SecCodeCopySigningInformation`, which `SecCode.h` permits although the C typedef imports into Swift as `SecStaticCode`. No task port of another process is requested. Other users' processes and protected targets may be restricted; treat that as unresolved identity, and do not fall back to a PID lookup.

## Code-signature checker

`CodeSignatureChecker` (`Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift`) checks code in process, on the public Security.framework API.

```swift
let checker = CodeSignatureChecker()                       // depth: .executableOnly (default) or .full, cache capacity, time to live
let report = try checker.inspect(auditToken: token)       // SecCode for the process, SecStaticCode for its bundle
let facts  = try checker.inspect(path: "/System/Applications/Calculator.app")   // bundle or tool on disk
try checker.evaluate(requirement: text, auditToken: token)   // RequirementOutcome: satisfied / unsatisfied / indeterminate / malformedRequirement
checker.evaluate(requirement: text, path: path)
CodeSignatureChecker.isWellFormedRequirement(text)
```

What a `CodeSignatureReport` holds: the executable path Security reports (never a pid lookup), the running code's facts (`identifier`, `teamIdentifier`, `cdHash`, `designatedRequirement`, `SignatureKind`, platform flag, signing flags), dynamic validity checked before and after the metadata was read, the on-disk bundle's `StaticCodeFacts` (path, facts, every CDHash on disk, static validity, whether resources were hashed) and `onDiskMatchesRunning`. `SignatureKind` is `unsigned`, `adHoc`, `apple` (valid and `anchor apple`), `developer` (`anchor apple generic`), `otherAnchor` or `invalid`; it maps to the alert texts "Not signed", "Ad-hoc", "Signed by", "Untrusted signature by" and "Invalid signature". It is not a trust decision.

**Cache.** Static facts (designated requirement, on-disk validity, CDHashes) and requirement outcomes are cached by (executable path, CDHash). Dynamic validity of a process is never cached: two processes from one file can differ. The key also carries the executable's size, modification time and inode, and an entry expires after `timeToLive` (300 s), because a cached "valid" would otherwise survive tampering that does not touch the signature blob, and certificate expiry changes an outcome without touching the file. An indeterminate outcome is never cached. The default static depth skips hashing individual resource files (a flow should not wait seconds for a large application); `.full` hashes them. The cache is bounded (1024 entries) and counts hits and misses.

**An observed limit.** When an updater replaces a running program by renaming a new file over it, Security can no longer name the running image: `SecCodeCopyGuestWithAttributes` fails with OSStatus 100002 (ENOENT) and `inspect(auditToken:)` throws `guestLookupFailed`. The old process is never reported with the new file's identity. The same happens to a program that deletes its own file while it runs, and then the kernel gives no path either. The service must not refuse the flows of such a process, because the filter lets a refused flow through. `TrustedFlowResolver` sends them through the policy as those of an unknown program: by the last path known for exactly that process (`lastKnownPath`), else by a name of its own (`/Unknown Program <pid>-<pid version>`), and never with a signature. A new launch from that path is checked against the stored requirement as usual.

## Tests

```bash
swift test --package-path process-identity --scratch-path <scratch>/identity
```

`/usr/bin/true` and `/System/Applications/Calculator.app` on disk (Apple-signed, identifier, no team, platform flag, designated requirement, CDHash), full-depth resource validation, a requirement satisfied by its own code and not by others (including `identifier (` as malformed), cache hits, bounds and time-to-live expiry with an injected clock, an unsigned executable built with the linker's `-no_adhoc_codesign` (kind `unsigned`, nothing satisfied), an ad hoc executable on disk, a running ad hoc child checked dynamically and statically (its own audit token, requirement satisfied and refused, agreement with `resolveTrustedAuditToken`), a replaced file under a running process, the test process itself, and malformed or stale-version tokens (no pid fallback). Nothing is signed by hand, no identity is used, and no application is launched (the child programs are built by the test with `swiftc`).

Not covered: exec races, changing credentials, revoked or expired developer certificates, other users and protected processes.
