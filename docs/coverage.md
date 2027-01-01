# What OpenConnection covers

The other tools are described by what people use them for. **Tests** means automated tests in this repository. **VM** means also
seen working in the test virtual machine (macOS 27, December 2026), with System Integrity Protection and code-signing enforcement
off. Release 0.1.0 was also installed, used to block a list, updated and removed in a virtual Mac with macOS's normal protections on
(January 2027). **Nothing else here has been checked on a normally secured Mac.**

| Use | Tool | Covered here | How checked | Still needs the other tool |
| --- | --- | --- | --- | --- |
| Ask, allow or block outgoing connections per program | Little Snitch, LuLu | Yes, but see the first two gaps | Tests, VM | Where a connection must never slip through |
| Block everything; silent modes | Little Snitch, LuLu | Yes. A new install starts by allowing. Block Everything stayed closed through three crashes of the service in a row | Tests, VM | As above |
| Allow Apple's programs, notice a changed program, VirusTotal | LuLu | Yes | Tests; VirusTotal not checked | Changes are noticed only for rules made from a question |
| Incoming connections | Little Snitch | Filtered | Tests; VM only from the same Mac | Until tried from another machine |
| Live list, history, traffic per program, map | Little Snitch | Yes | Tests, VM | |
| Block lists and online subscriptions | Little Snitch, LuLu, Pi-hole | Yes: plain names, hosts files, simple Adblock names, addresses | Tests, VM: a list of 150,000 names, imported at once and blocking within milliseconds | |
| Encrypted DNS | Little Snitch | DoH, DoT, DoQ | Tests, VM | |
| Block names before they resolve, with a lookup log | Pi-hole | Yes, for this Mac | Tests, VM (blocking) | Every other device on the network; dnsmasq and regular-expression lists |
| Profiles that follow the network | Little Snitch | By Wi-Fi, router or VPN | Tests | A VPN started from Terminal without a network service |
| List everything that starts by itself | KnockKnock | No. The Apps page lists only programs that connected | | KnockKnock |
| Warn when something new sets itself to start | BlockBlock | No | | BlockBlock |

## What is missing, most important first

1. A longer check on normally secured Macs, and on macOS 15 and 26. The signed release 0.1.0 was installed, updated and removed
   on one (macOS 27, in a VM).
2. Some connections pass when they should not: while the service is away (by default), and when the program or the connection
   cannot be identified.
3. Anything about programs that install themselves to start (KnockKnock, BlockBlock).
4. Noticing programs that read network traffic past the filter: it needs Apple's Endpoint Security permission, so it does not run.
5. A rule for "only through the VPN".
6. Live checks of IPv6, VPNs, sleep and wake, and a second user of the Mac.
7. Blocking for a whole network.
8. Rules proposed from what a program was seen doing.
