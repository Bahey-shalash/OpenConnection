# Third-party notices

OpenConnection's own code is under the [GNU General Public License, version 3](LICENSE) only. It uses no third-party Swift packages. These data sets are not ours:

| What | Where | Licence |
| --- | --- | --- |
| [Public Suffix List](https://publicsuffix.org), © its contributors | [`public_suffix_list.dat`](traffic-stats/Sources/TrafficStats/Resources/public_suffix_list.dat), unmodified, in the repository and in the app | [Mozilla Public License 2.0](https://mozilla.org/MPL/2.0/) |
| [DB-IP](https://db-ip.com) "IP to City Lite" | Not in the repository. If you build the map database, the app contains it in a compact format of our own | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); see [ATTRIBUTION.txt](geo-lookup/Data/ATTRIBUTION.txt) |

An app that contains the DB-IP data must keep the line "IP Geolocation by DB-IP" visible wherever locations are shown. OpenConnection does.

**Online blocklists** are downloaded from their authors when you choose them, and each has its own licence. None is part of this repository or
of the app. The suggested ones come from StevenBlack, OISD, HaGeZi, Peter Lowe and Phishing Army.

**Maps** in the app are Apple's and come through MapKit. The map visible in the pictures `docs/images/home-*` and `docs/images/map-*` belongs to Apple
and its data providers. It is **not** under OpenConnection's licence, the GPLv3, and that licence gives you no right to reuse it. Apple's mark and the "Legal"
link in these pictures must stay visible.
