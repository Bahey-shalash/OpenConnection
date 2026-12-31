# GeoLookup: IP address to location

Swift package `geo-lookup` with the library `GeoLookup` and the tool `geo-build`. It answers "where is this IP address" for the world map. No third-party code, and no network access except the daemon's monthly download.

## Data source and licence

| Item | Value |
|---|---|
| Database | DB-IP "IP to City Lite" (continent, country, region, city, latitude, longitude per IPv4/IPv6 range) |
| Source URL | `https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz` (page: `https://db-ip.com/db/download/ip-to-city-lite`) |
| Archive size | 85 827 400 bytes, 7 786 864 rows, 692 751 220 bytes as CSV |
| SHA-256 of the archive | `d0a4d9446c1e5b826b95f99ed3b3ce151b9844df0044fe223a636cde26c75f2a` (DB-IP publishes no hash; this is the one we computed) |
| Licence | Creative Commons Attribution 4.0 International (CC BY 4.0), `https://creativecommons.org/licenses/by/4.0/` |
| Required attribution | "IP Geolocation by DB-IP" with a link to `https://db-ip.com`, visible wherever the data is shown. `GeoSource.attribution` holds the text, the file carries it, the service sends it with the map summary (`TrafficGeoSummary.attribution`), the app bundle ships `Contents/Resources/ATTRIBUTION.txt`. Clients must show it under the map. |
| Stored in this folder | `Data/SOURCE.json` (provenance and hashes), `Data/ATTRIBUTION.txt`. The converted `Data/geoip.ocgeo` (about 51 MiB, untracked, built with `geo-build`) is not in git. The archive is not kept; it can be fetched again from the URL. |

Format choice: CSV rather than MMDB. The CSV is plain text, so the converter needs no MaxMind-style tree walker; the archive is gzip, which the system `Compression` framework inflates (`GzipStreamDecoder` adds the gzip header/trailer and checks the CRC-32 and size).

## Compact format (`OCGEOIP1`, `Sources/GeoLookup/GeoFormat.swift`)

Little endian. A 208-byte header with nine section offsets, then: metadata JSON (`GeoMetadata`: source URL, file name, archive SHA-256, dataset month, licence, attribution, counts), 251 countries, 3 912 regions, a string pool, 562 500 places (country, region, city, latitude and longitude in micro-degrees), and for each address family a block index plus delta-coded ranges (64 entries per block, LEB128). IPv4 keys are the 32-bit address, IPv6 keys the **high 64 bits**. Ranges are gap free from address 0 to the end of the space (gaps in the source become "no data"). A SHA-256 of everything before it is the trailer.

| | source CSV | archive | compact file |
|---|---|---|---|
| bytes | 692 751 220 | 85 827 400 | 53 830 012 |
| IPv4 ranges | 3 620 434 | | 3 620 434 |
| IPv6 ranges | 4 166 430 | | 4 165 940 |

Lookup is a binary search over the block index plus at most 63 varint steps: 100 000 random IPv4 lookups take about 0.3 s in a debug build (3 microseconds each).

Approximation, stated plainly: IPv6 matching uses the network prefix only. 13 070 source ranges start or end inside a /64; at /64 granularity the later range owns the shared /64. Nothing is allocated below a /64, so this costs no real precision, but it is not an exact replay of the CSV. "ZZ" (unknown/reserved) ranges answer "no location".

## API

- `GeoDatabase(contentsOf:verifyChecksum:)`, `lookup("8.8.8.8")` / `lookup(ipv4:)` / `lookup(ipv6High:)` -> `GeoLocation?` (country, continent, region, city, latitude, longitude). IPv4-mapped IPv6 addresses count as IPv4. The file is untrusted: sections and counts are bounds-checked at load, lookups never read outside validated windows, `validateDeeply()` walks every place and range (used before installing an update).
- `GeoDatabaseBuilder` (streaming CSV bytes -> file; rejects unsorted, overlapping or malformed rows with the line number) and `GeoArchive.buildDatabase(fromGzipCSV:...)`.
- `GeoDatabaseStore`: the daemon-owned directory: `geoip.ocgeo` (current), `geoip.ocgeo.previous` (last good), `geo-state.json`. `install` swaps with `renamex_np(RENAME_SWAP)` so a reader sees the old or the new file; a damaged current file falls back to the previous one, then to a shipped seed. A `geo-state.json` that cannot be used is kept as `geo-state.json.damaged` and logged; the new state counts a failed attempt, so the retry delay still applies.
- `GeoDatabaseUpdater`: the monthly procedure, run only when the daemon's `geoUpdatesEnabled` setting is on (off by default). HTTPS from `download.db-ip.com` only (`GeoSource.isAllowedDownload`), this month's file, else the previous month's if nothing newer is installed; records the archive SHA-256; builds beside the current file, validates completely (deep check, range floors, no shrinking below half of the installed dataset); swaps atomically; keeps the last good file; backs off 6 h after a failure and 24 h when the month is not published yet; never overlaps itself. A cancelled check stops the build, installs nothing and is not counted as a failure; if the state cannot be written, the retry delay is kept in memory. The downloader is injected (`GeoDownloading`); the daemon supplies the URLSession one.
- `geo-build`: `swift run -c release geo-build --input dbip-city-lite-2026-10.csv.gz --month 2026-10 --output Data/geoip.ocgeo` (about 12 s for the real dataset; prints the metadata and validates the result).

## Tests

`swift test --package-path geo-lookup --scratch-path <scratch>/geo -Xswiftc -warnings-as-errors`. No network. Builder and lookup (boundaries, gaps, quoted fields, missing coordinates, IPv6 prefix truncation, 1 000-range multi-block fixtures, bad rows), robustness (a flipped byte at every 7th position is caught by the checksum; 600 random corruptions never crash lookups; deep validation catches damage when the checksum is skipped), gzip (1-byte chunks, truncation, CRC and size errors, trailing data), store and updater with a fake downloader (first install with recorded hashes, monthly swap keeping the previous file, failure back-off, force, not-yet-published fallback, implausible and damaged datasets refused, concurrent check refused, fallback to previous and to seed, corrupt state file), and spot checks on the real database (skipped when the file is absent): 8.8.8.8 is US, 1.1.1.1 is AU, 100 000 lookups.

## Limits

Accuracy is DB-IP Lite's: country level is good, city level is approximate, and anycast/CDN addresses locate where the operator registered them. The source has no "anonymous proxy" or "satellite" categories; local-network addresses are classified by the service from the address itself. The monthly download is only tested against fakes and URLProtocol stubs, not the real server.
