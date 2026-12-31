#!/usr/bin/env python3
"""Check a built OpenConnection.app and print the evidence as JSON on stdout.

build.py runs this after xcodebuild and saves stdout as Verification/layout-<stamp>.json:

    verify.py <path to OpenConnection.app> [--signed-team <TEAM ID>]

It checks the bundle layout, the Info.plists and the launchd job, the identities and Mach services the daemon pins,
the static linkage and symbols of every binary, the bundled resources, the entitlements source files in Config/ and,
with --signed-team, the code signatures. It never activates a system extension or registers the daemon. It does run
the built daemon once, with --validate-settings on a temporary copy of the settings it would give a new Mac, and once
before that, with --default-settings, to have it print them (no Keychain access, no listeners, nothing registered).

Every check is an explicit test that stops with a message on stderr and exit status 1, so `python3 -O` cannot turn
the checks off. Standard library only, because the build machine has a stock python3.
"""
import argparse
import hashlib
import json
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

DEPLOYMENT_DIRECTORY = pathlib.Path(__file__).resolve().parent
CONFIG_DIRECTORY = DEPLOYMENT_DIRECTORY / 'Config'
REPOSITORY_DIRECTORY = DEPLOYMENT_DIRECTORY.parent

# The names the build must carry come from identities.json, the same file generate.py writes them from. The checks below still
# compare the built bundle against them, so a build that drifted from the file fails.
IDENTITIES = json.loads((DEPLOYMENT_DIRECTORY / 'identities.json').read_text())
APP_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['app']
FILTER_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['filter']
ENDPOINT_SECURITY_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['endpointSecurity']
DAEMON_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['daemon']
COMMAND_LINE_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['cli']
PROVIDER_MACH_SERVICE = IDENTITIES['machServices']['provider']
AGENT_MACH_SERVICE = IDENTITIES['machServices']['agent']
LIFECYCLE_MACH_SERVICE = IDENTITIES['machServices']['lifecycle']
TEAM_PATTERN = IDENTITIES['team']['pattern']

FILTER_BUNDLE_PATH = 'Contents/Library/SystemExtensions/' + FILTER_BUNDLE_IDENTIFIER + '.systemextension'
ENDPOINT_SECURITY_BUNDLE_PATH = 'Contents/Library/SystemExtensions/' + ENDPOINT_SECURITY_BUNDLE_IDENTIFIER + '.systemextension'
LAUNCHD_JOB_PATH = 'Contents/Library/LaunchDaemons/' + IDENTITIES['launchd']['plist']

FILTER_DATA_PROVIDER_SLOT = 'com.apple.networkextension.filter-data'
DNS_PROXY_PROVIDER_SLOT = 'com.apple.networkextension.dns-proxy'
NETWORK_EXTENSION_ENTITLEMENT = 'com.apple.developer.networking.networkextension'
ENDPOINT_SECURITY_ENTITLEMENT = 'com.apple.developer.endpoint-security.client'
DAEMON_MACH_SERVICES = {PROVIDER_MACH_SERVICE, AGENT_MACH_SERVICE, LIFECYCLE_MACH_SERVICE}
DAEMON_SETTINGS_PATH = IDENTITIES['paths']['dataDirectory'] + '/settings.json'
DAEMON_SETTINGS_ARGUMENTS = ['--settings', DAEMON_SETTINGS_PATH]

# What the signing tools add to every signature on their own. Everything else in a signature must come from Config/.
IDENTITY_ENTITLEMENTS = {'com.apple.application-identifier', 'com.apple.developer.team-identifier'}
DEBUGGER_ENTITLEMENTS = {'get-task-allow', 'com.apple.security.get-task-allow'}
# The entitlements file each binary is signed with. The daemon and the command line tool ask for nothing.
ENTITLEMENT_FILES = {'app': 'App.entitlements', 'filter': 'Filter.entitlements', 'endpointsecurity': 'EndpointSecurity.entitlements'}

# Static module frameworks must be linked in, never referenced at run time from the build directory.
BUILD_DIRECTORY_FRAMEWORK_REFERENCE = re.compile(
    r'@rpath/(?:PolicyCore|PolicyWire|PolicyService|AgentClient|DaemonHost|ProcessIdentityBoundary|AuditTokenSupport'
    r'|DNSResolver|DNSProxyCore|GeoLookup|OpenConnectionUpdater|TrafficStats|SubscriptionUpdater|OpenConnectionKit|OpenConnectionCLI|Clocks'
    r'|FileSystemPort'
    r'|HTTPTransport|GroupMembershipPort)\.framework')

# The signing identifier each binary must carry, keyed by the names used in the JSON "artifacts" section.
SIGNING_IDENTIFIERS = {
    'app': APP_BUNDLE_IDENTIFIER,
    'filter': FILTER_BUNDLE_IDENTIFIER,
    'endpointsecurity': ENDPOINT_SECURITY_BUNDLE_IDENTIFIER,
    'daemon': DAEMON_BUNDLE_IDENTIFIER,
    'cli': COMMAND_LINE_BUNDLE_IDENTIFIER,
}

# Symbol name fragments checked with substring matches against mangled names: layout evidence only.
FILTER_DNS_EXCEPTION_SYMBOLS = ['DNSRoutedUpstream', 'DNSRoutingTable', 'DNSExceptionRule', 'DNSActiveProfileWatcher', 'adoptStoredSettings']
FILTER_DOH_BOOTSTRAP_SYMBOLS = ['NWDoHLink', 'DoHConnectionPool', 'HTTP2DoHConnection', 'HPACKDecoder']
HOST_DNS_SYMBOLS = ['DNSExceptionRule', 'DNSRoutingTable', 'DNSSettingsConversionError', 'applyDNSSettings']
FILTER_TELEMETRY_SYMBOLS = ['DNSTelemetryCollector', 'DNSTelemetryReporter', 'DNSQueryEvent']
DAEMON_GEO_AND_TELEMETRY_SYMBOLS = [
    'GeoDatabaseUpdater', 'GeoUpdateScheduler', 'GeoDatabaseProvider', 'HTTPGeoDownloader', 'DNSTelemetryHub', 'GeoDatabaseStore',
]
ENDPOINT_SECURITY_CLIENT_CALLS = ['es_new_client', 'es_subscribe', 'es_delete_client']
ENDPOINT_SECURITY_SYMBOLS = [
    'ESProcessLifecycleSource', 'ESEventConversion', 'ProcessLifecycleRelay', 'XPCLifecycleSender', 'EndpointSecurityRuntime',
    'ProcessLifecycleEvent',
]
ENDPOINT_SECURITY_SUBSCRIBED_EVENTS = ['ES_EVENT_TYPE_NOTIFY_EXEC', 'ES_EVENT_TYPE_NOTIFY_EXIT']

GEO_ATTRIBUTION = 'IP Geolocation by DB-IP'
GEO_DOWNLOAD_HOST = 'download.db-ip.com'
GEO_SEED_MAGIC = b'OCGEOIP1'
MINIMUM_GERMAN_ENTRIES = 600

# A name only the demonstration content has, which is compiled in and out together with the developer switches (deployment/README.md). The names of
# the switches do not tell: they are in every build, and a distribution build answers nothing for them.
DEVELOPMENT_MARKER = 'Example Blocklist'
DEVELOPMENT_MARKER_SOURCE = 'app/Sources/OpenConnectionKit/Models/DemoData.swift'

# Recorded in the JSON. The verifier does run one executable, the built daemon with --default-settings and --validate-settings
# (daemon_default_settings), and says so here.
LIMITATIONS = [
    'One executable was launched: the built daemon, with --default-settings and then with --validate-settings on a temporary copy of '
    'what it printed (no Keychain access, no listener, nothing registered). No other executable was launched.',
    'No system extension or launchd service was activated.',
    'Layout and static linkage do not prove provisioning, runtime IPC, enforcement, or OS callbacks.',
]


class VerificationFailed(Exception):
    """A check failed. The message says which one."""


def require(condition, message):
    """Stop the verification with `message` unless `condition` holds. Unlike `assert`, this survives `python -O`."""
    if not condition:
        raise VerificationFailed(message)


def read_plist(path):
    """Load a property list file (XML or binary)."""
    return plistlib.loads(path.read_bytes())


def read_bundle_info(bundle):
    """Load the Info.plist of an .app or .systemextension bundle."""
    return read_plist(bundle / 'Contents/Info.plist')


def read_config_entitlements(file_name):
    """Load one entitlements source file that generate.py wrote into Config/."""
    return read_plist(CONFIG_DIRECTORY / file_name)


def tool_output(command):
    """Run a read-only inspection tool (file, otool, nm, plutil) and return its stdout; a failing tool stops the run."""
    return subprocess.check_output(command, text=True)


class BuiltApp:
    """The bundle under test: its paths, its parsed plists, and the symbol tables of its binaries (read once each)."""

    def __init__(self, app_path):
        self.path = app_path.resolve()
        self.filter_bundle = self.path / FILTER_BUNDLE_PATH
        self.endpoint_security_bundle = self.path / ENDPOINT_SECURITY_BUNDLE_PATH
        # A build made with --no-endpoint-security (its entitlement needs Apple's approval) has no second extension.
        self.has_endpoint_security = self.endpoint_security_bundle.is_dir()
        self.app_info = read_bundle_info(self.path)
        self.filter_info = read_bundle_info(self.filter_bundle)
        self.endpoint_security_info = read_bundle_info(self.endpoint_security_bundle) if self.has_endpoint_security else None
        self.launchd_job = None
        self.binaries = {}
        self._symbol_tables = {}

    def load_launchd_job(self):
        """Read the launchd job that SMAppService registers from inside the bundle."""
        self.launchd_job = read_plist(self.path / LAUNCHD_JOB_PATH)

    def locate_binaries(self):
        """Find every executable, keyed by the names used in the JSON report."""
        self.binaries = {
            'app': self.path / 'Contents/MacOS' / self.app_info['CFBundleExecutable'],
            'filter': self.filter_bundle / 'Contents/MacOS' / self.filter_info['CFBundleExecutable'],
            'daemon': self.path / self.launchd_job['BundleProgram'],
            'cli': self.path / 'Contents/Helpers/openconnection',
        }
        if self.has_endpoint_security:
            self.binaries['endpointsecurity'] = self.endpoint_security_bundle / 'Contents/MacOS' / self.endpoint_security_info['CFBundleExecutable']

    def symbols(self, binary_name, nm_flags):
        """Output of `nm <flags>` for one binary: -a all symbols, -u undefined (referenced), -U -g defined globals."""
        key = (binary_name, tuple(nm_flags))
        if key not in self._symbol_tables:
            table = tool_output(['nm'] + list(nm_flags) + [str(self.binaries[binary_name])])
            if '-u' not in nm_flags:  # what a binary refers to stays in it; what it defines is only in the .dSYM of a stripped one
                table += self.debug_symbols(binary_name, nm_flags)
            self._symbol_tables[key] = table
        return self._symbol_tables[key]

    def debug_symbols(self, binary_name, nm_flags):
        """The same from the .dSYM next to the app, which must belong to this very binary. An unstripped binary needs none."""
        binary = self.binaries[binary_name]
        bundle = binary.parents[2].name if binary.parent.name == 'MacOS' else binary.name
        debug_file = self.path.parent / (bundle + '.dSYM') / 'Contents/Resources/DWARF' / binary.name
        if not debug_file.is_file():
            # Without this, every "does not contain" check would pass on a binary that shows nothing.
            require(' t _$s' in tool_output(['nm', '-a', str(binary)]), f'{binary.name} is stripped and has no .dSYM next to the app')
            return ''
        identifiers = [tool_output(['dwarfdump', '--uuid', str(file)]).split()[1] for file in (binary, debug_file)]
        require(identifiers[0] == identifiers[1], f'the .dSYM of {binary.name} belongs to another build')
        return tool_output(['nm'] + list(nm_flags) + [str(debug_file)])

    def all_symbols(self, binary_name):
        return self.symbols(binary_name, ['-a'])

    def undefined_symbols(self, binary_name):
        return self.symbols(binary_name, ['-u'])

    def defined_symbols(self, binary_name):
        # Local symbols count too: a release build exports none, and macOS finds the classes through the Objective-C class list.
        return self.symbols(binary_name, ['-U'])

    def binary_bytes(self, binary_name):
        return self.binaries[binary_name].read_bytes()


# ---------------------------------------------------------------------------------------------------------------------
# Bundle identities, providers and Mach services
# ---------------------------------------------------------------------------------------------------------------------

def check_bundle_identities(app):
    """The app and filter carry the expected identifiers, and the filter is a correctly named system extension."""
    require(app.app_info['CFBundleIdentifier'] == APP_BUNDLE_IDENTIFIER, 'the app bundle identifier is not ' + APP_BUNDLE_IDENTIFIER)
    require(app.filter_info['CFBundleIdentifier'] == FILTER_BUNDLE_IDENTIFIER, 'the filter bundle identifier is not ' + FILTER_BUNDLE_IDENTIFIER)
    require(app.filter_info['CFBundlePackageType'] == 'SYSX', 'the filter bundle is not a system extension (CFBundlePackageType SYSX)')
    # OSSystemExtensionRequest finds an extension only if its bundle is named <CFBundleIdentifier>.systemextension.
    require(app.filter_bundle.name == app.filter_info['CFBundleIdentifier'] + '.systemextension',
            'the filter bundle is not named <CFBundleIdentifier>.systemextension')
    require(app.filter_info.get('NSSystemExtensionUsageDescription'), 'network extensions must carry NSSystemExtensionUsageDescription')


def check_filter_mach_service_group(app):
    """NEMachServiceName must start with an App Group the extension's entitlements declare (source file in Config/)."""
    filter_groups = read_config_entitlements('Filter.entitlements').get('com.apple.security.application-groups', [])
    # A build without a team has no prefix to take off.
    mach_service_without_team = re.sub('^' + TEAM_PATTERN + r'\.', '', app.filter_info['NetworkExtension']['NEMachServiceName'])
    group_prefixes = [group.replace('$(TeamIdentifierPrefix)', '') for group in filter_groups]
    require(any(mach_service_without_team.startswith(prefix) for prefix in group_prefixes), 'NEMachServiceName is not under an App Group')


def check_filter_providers(app):
    """Exactly two provider slots, each with our own class."""
    provider_classes = app.filter_info['NetworkExtension']['NEProviderClasses']
    require(provider_classes[FILTER_DATA_PROVIDER_SLOT] == 'OpenConnectionXPCFilterDataProvider',
            'the filter-data provider class is not OpenConnectionXPCFilterDataProvider')
    require(provider_classes[DNS_PROXY_PROVIDER_SLOT] == 'OpenConnectionDNSProxyProvider',
            'the dns-proxy provider class is not OpenConnectionDNSProxyProvider')
    require(set(provider_classes) == {FILTER_DATA_PROVIDER_SLOT, DNS_PROXY_PROVIDER_SLOT},
            'the filter declares provider slots other than filter-data and dns-proxy')


def check_filter_daemon_pins(app):
    """The filter knows the daemon's provider Mach service and bundle identifier."""
    require(app.filter_info['OpenConnectionPolicyServiceName'] == PROVIDER_MACH_SERVICE,
            'the filter policy service name is not ' + PROVIDER_MACH_SERVICE)
    require(app.filter_info['OpenConnectionPolicyBundleIdentifier'] == DAEMON_BUNDLE_IDENTIFIER,
            'the filter policy bundle identifier is not ' + DAEMON_BUNDLE_IDENTIFIER)


def check_launchd_job(app):
    """The launchd job runs the embedded daemon and declares exactly the three daemon Mach services."""
    require(app.launchd_job['BundleProgram'] == 'Contents/Library/LaunchServices/openconnection-daemon',
            'the launchd job does not run Contents/Library/LaunchServices/openconnection-daemon')
    require(set(app.launchd_job['MachServices']) == DAEMON_MACH_SERVICES,
            'the launchd job does not declare exactly the provider, agent and lifecycle Mach services')


def check_endpoint_security_info(app):
    """The Endpoint Security extension is its own bundle with its own identity and no NetworkExtension provider; it
    talks to the daemon over a separate, separately pinned Mach role."""
    info = app.endpoint_security_info
    require(info['CFBundleIdentifier'] == ENDPOINT_SECURITY_BUNDLE_IDENTIFIER,
            'the Endpoint Security bundle identifier is not ' + ENDPOINT_SECURITY_BUNDLE_IDENTIFIER)
    require(info['CFBundlePackageType'] == 'SYSX', 'the Endpoint Security bundle is not a system extension (CFBundlePackageType SYSX)')
    require('NetworkExtension' not in info, 'the Endpoint Security extension must not declare network providers')
    require(info['NSEndpointSecurityEarlyBoot'] is False and info['NSEndpointSecurityRebootRequired'] is False,
            'the Endpoint Security extension must not request early boot or a reboot')
    require(info['OpenConnectionLifecycleServiceName'] == LIFECYCLE_MACH_SERVICE,
            'the Endpoint Security lifecycle service name is not ' + LIFECYCLE_MACH_SERVICE)
    require(info['OpenConnectionPolicyBundleIdentifier'] == DAEMON_BUNDLE_IDENTIFIER,
            'the Endpoint Security policy bundle identifier is not ' + DAEMON_BUNDLE_IDENTIFIER)
    require('OpenConnectionPolicyServiceName' not in info, 'the Endpoint Security extension must not know the filter provider role')


# ---------------------------------------------------------------------------------------------------------------------
# Binaries: layout, linkage, signatures
# ---------------------------------------------------------------------------------------------------------------------

def check_signature(binary_name, signature_details, signed_team, binary):
    """In signed mode: the binary is signed by `signed_team` with its own identifier, not ad hoc, and verifies."""
    require(re.fullmatch(TEAM_PATTERN, signed_team), '--signed-team must be a ten-character team ID')
    require('TeamIdentifier=' + signed_team in signature_details, binary_name + ' is not signed by team ' + signed_team)
    require('Signature=adhoc' not in signature_details and 'flags=0x20002(adhoc' not in signature_details,
            binary_name + ' has an ad-hoc signature')
    expected_identifier = SIGNING_IDENTIFIERS[binary_name]
    require('Identifier=' + expected_identifier + '\n' in signature_details,
            binary_name + ' is not signed with identifier ' + expected_identifier)
    subprocess.run(['codesign', '--verify', '--strict', str(binary)], check=True)
    check_embedded_entitlements(binary_name, embedded_entitlements(binary), signed_team, for_distribution='Authority=Developer ID' in signature_details)
    if 'Authority=Developer ID' in signature_details:
        require(re.search(r'^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime', signature_details, re.M), binary_name + ' is signed without the hardened runtime')
        require(re.search(r'^Timestamp=', signature_details, re.M), binary_name + ' is signed without a secure timestamp')


def check_developer_switches(app_bytes, signature_details):
    """An app signed for distribution has no developer switches and no made-up content. One signed for development has them, which shows that the
    marker still tells the two apart."""
    require(DEVELOPMENT_MARKER in (REPOSITORY_DIRECTORY / DEVELOPMENT_MARKER_SOURCE).read_text(encoding='utf-8'),
            DEVELOPMENT_MARKER_SOURCE + ' no longer contains ' + repr(DEVELOPMENT_MARKER) + ': choose another DEVELOPMENT_MARKER')
    present = DEVELOPMENT_MARKER.encode() in app_bytes
    if 'Authority=Developer ID' in signature_details:
        require(not present, 'the app is signed for distribution and has the developer switches: build it with --configuration Release')
    else:
        require(present, 'the app is signed for development and lacks ' + repr(DEVELOPMENT_MARKER)
                + ', so this check could not find it in a distribution build either')


def embedded_entitlements(binary):
    """The entitlements inside the signature of `binary`: the ones macOS goes by. A program that asks for none has an empty set."""
    output = subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', str(binary)], check=True, capture_output=True).stdout
    return plistlib.loads(output) if output.strip() else {}


def check_embedded_entitlements(binary_name, embedded, signed_team, for_distribution):
    """The signature carries what Config/ asks for, value for value, and nothing more than the signing tools add. A profile without the
    network extension leaves an app that signs, starts and then cannot turn its filter on."""
    file_name = ENTITLEMENT_FILES.get(binary_name)
    source = json.dumps(read_config_entitlements(file_name)) if file_name else '{}'
    expected = json.loads(source.replace('$(TeamIdentifierPrefix)', signed_team + '.'))
    # A Developer ID export of a development archive renames the NetworkExtension values to their distribution forms.
    if for_distribution and NETWORK_EXTENSION_ENTITLEMENT in expected:
        expected[NETWORK_EXTENSION_ENTITLEMENT] = [value.removesuffix('-systemextension') + '-systemextension'
                                                   for value in expected[NETWORK_EXTENSION_ENTITLEMENT]]
    for key, value in expected.items():
        require(embedded.get(key, False) == value, f'{binary_name} is signed with {key} = {embedded.get(key)!r}, not {value!r}')
    extra = set(embedded) - set(expected) - IDENTITY_ENTITLEMENTS - (set() if for_distribution else DEBUGGER_ENTITLEMENTS)
    require(not extra, f'{binary_name} is signed with entitlements nobody asked for: ' + ', '.join(sorted(extra)))


def inspect_binaries(app, signed_team):
    """Check every executable and return the "artifacts" report: path, size, hash, file type, libraries, signature."""
    artifacts = {}
    for binary_name, binary in app.binaries.items():
        require(binary.is_file() and binary.stat().st_mode & 0o111, str(binary) + ' is missing or not executable')
        file_kind = tool_output(['file', str(binary)]).strip()
        require('Mach-O' in file_kind, str(binary) + ' is not a Mach-O binary')
        libraries = tool_output(['otool', '-L', str(binary)])
        require(not BUILD_DIRECTORY_FRAMEWORK_REFERENCE.search(libraries),
                binary_name + ' refers to a build-directory module framework at run time instead of linking it statically')
        # codesign -d writes its details to stderr; an unsigned binary is recorded as such, not rejected.
        signature = subprocess.run(['codesign', '-d', '--verbose=4', str(binary)], capture_output=True, text=True)
        artifacts[binary_name] = {
            'path': str(binary),
            'bytes': binary.stat().st_size,
            'sha256': hashlib.sha256(binary.read_bytes()).hexdigest(),
            'file': file_kind,
            'libraries': libraries,
            'signature': signature.stderr,
        }
        if signed_team:
            check_signature(binary_name, signature.stderr, signed_team, binary)
    return artifacts


# ---------------------------------------------------------------------------------------------------------------------
# DNS proxy and filter
# ---------------------------------------------------------------------------------------------------------------------

def check_filter_provider_symbols(app):
    """Both provider classes are defined (not merely referenced) in the extension, and the DNS provider derives from
    the SDK's NEDNSProxyProvider."""
    require('_OBJC_CLASS_$_OpenConnectionXPCFilterDataProvider' in app.all_symbols('filter'),
            'the filter extension has no OpenConnectionXPCFilterDataProvider class symbol')
    defined = app.defined_symbols('filter')
    require(re.search(r' [SsDd] _OBJC_CLASS_\$_OpenConnectionDNSProxyProvider$', defined, re.M),
            'DNS proxy provider class is not defined in the extension')
    require(re.search(r' [SsDd] _OBJC_CLASS_\$_OpenConnectionXPCFilterDataProvider$', defined, re.M),
            'filter data provider class is not defined in the extension')
    require('_OBJC_CLASS_$_NEDNSProxyProvider' in app.undefined_symbols('filter'), 'extension does not reference NEDNSProxyProvider')


def check_filter_links_network_frameworks(artifacts):
    """The filter links NetworkExtension and Network."""
    filter_libraries = artifacts['filter']['libraries']
    require('NetworkExtension.framework' in filter_libraries and 'Network.framework' in filter_libraries,
            'the filter extension does not link NetworkExtension.framework and Network.framework')


def check_dns_settings_key(app):
    """The settings schema key is shared by host and extension."""
    for binary_name in ('filter', 'app'):
        require(b'OpenConnectionDNSProxySettings' in app.binary_bytes(binary_name), binary_name + ' lacks the DNS proxy settings key')


def check_resolver_linked(app):
    """The resolver module is linked statically into the extension."""
    require('DNSResolver' in app.all_symbols('filter'), 'resolver package is not linked into the extension')


def check_dns_proxy_core_linked(app):
    """The pure DNS proxy module (DNSProxyCore, no NetworkExtension) is linked into the filter and the host; the host carries
    neither DNS proxy provider class, which only the filter's own sources define."""
    module = '12DNSProxyCore'  # the module's name as Swift mangles it
    require(module in app.all_symbols('filter'), 'the DNSProxyCore module is not linked into the extension')
    host_symbols = app.all_symbols('app')
    require(module in host_symbols, 'the DNSProxyCore module is not linked into the host')
    for provider in ('OpenConnectionDNSProxyProvider', 'OpenConnectionXPCFilterDataProvider'):
        require(provider not in host_symbols, 'the host contains the provider class ' + provider)


def check_dns_exception_symbols(app):
    """DNS exceptions, profile overrides and the DoH bootstrap are in the extension; the host carries the settings model
    and the app-settings conversion. Returns the "dns_exceptions" report."""
    extension_symbols = app.all_symbols('filter')
    for needed in FILTER_DNS_EXCEPTION_SYMBOLS + FILTER_DOH_BOOTSTRAP_SYMBOLS:
        require(needed in extension_symbols, 'extension lacks ' + needed)
    host_symbols = app.all_symbols('app')
    for needed in HOST_DNS_SYMBOLS:
        require(needed in host_symbols, 'host lacks ' + needed)
    return {
        'extension_symbols': FILTER_DNS_EXCEPTION_SYMBOLS,
        'doh_bootstrap_symbols': FILTER_DOH_BOOTSTRAP_SYMBOLS,
        'host_symbols': HOST_DNS_SYMBOLS,
    }


def check_traffic_stats_resources(app):
    """The bundled public suffix list sits where the shimmed Bundle.module looks: the app's Resources and next to the
    daemon executable, whose main bundle is its directory."""
    for folder in (app.path / 'Contents/Resources', app.path / 'Contents/Library/LaunchServices'):
        for resource in ('public_suffix_list.dat', 'public_suffix_list.source.json'):
            require((folder / resource).is_file(), str(folder / resource) + ' is missing')


def check_host_configures_dns_proxy(app):
    """The host configures NEDNSProxyManager next to NEFilterManager."""
    host_undefined = app.undefined_symbols('app')
    require('_OBJC_CLASS_$_NEDNSProxyManager' in host_undefined and '_OBJC_CLASS_$_NEFilterManager' in host_undefined,
            'the host does not reference NEDNSProxyManager and NEFilterManager')
    require('_OBJC_CLASS_$_NEDNSProxyProviderProtocol' in host_undefined, 'the host does not reference NEDNSProxyProviderProtocol')


def check_network_extension_entitlement_sources():
    """The entitlements source files request the content filter and DNS proxy for host and extension.

    These are the files in Config/, not the entitlements embedded in the binaries (an unsigned build does not apply
    them). Developer ID uses the -systemextension forms; an Apple Development build (build.py --development) the plain
    ones.
    """
    developer_id_values = {'dns-proxy-systemextension', 'content-filter-provider-systemextension'}
    development_values = {'dns-proxy', 'content-filter-provider'}
    for file_name in ('App.entitlements', 'Filter.entitlements'):
        values = set(read_config_entitlements(file_name)[NETWORK_EXTENSION_ENTITLEMENT])
        require(developer_id_values <= values or development_values <= values,
                file_name + ' does not request both content-filter-provider and dns-proxy (plain or -systemextension forms)')


# ---------------------------------------------------------------------------------------------------------------------
# Endpoint Security
# ---------------------------------------------------------------------------------------------------------------------

def check_endpoint_security(app, artifacts):
    """The ES extension links EndpointSecurity and not NetworkExtension, defines its event handling and calls the ES
    client API; least privilege holds both ways. Returns the "endpoint_security" report."""
    es_libraries = artifacts['endpointsecurity']['libraries']
    require('libEndpointSecurity' in es_libraries, 'the extension does not link EndpointSecurity')
    require('NetworkExtension' not in es_libraries, 'the Endpoint Security extension links NetworkExtension')

    es_undefined = app.undefined_symbols('endpointsecurity')
    for call in ENDPOINT_SECURITY_CLIENT_CALLS:
        symbol = '_' + call
        require(symbol in es_undefined, 'missing ' + symbol)
    es_symbols = app.all_symbols('endpointsecurity')
    for needed in ENDPOINT_SECURITY_SYMBOLS:
        require(needed in es_symbols, 'endpoint security extension lacks ' + needed)

    # Least privilege: the filter and the host do not link EndpointSecurity ...
    require('EndpointSecurity' not in artifacts['filter']['libraries'] and 'EndpointSecurity' not in artifacts['app']['libraries'],
            'the filter or the host links EndpointSecurity')
    # ... and the extension subscribes to notify events only (checked in its source).
    es_source = (REPOSITORY_DIRECTORY / 'endpoint-security' / 'EndpointSecurityClient.swift').read_text()
    require('ES_EVENT_TYPE_NOTIFY_EXEC' in es_source and 'ES_EVENT_TYPE_NOTIFY_EXIT' in es_source,
            'the Endpoint Security client does not subscribe to notify exec and exit')
    require('ES_EVENT_TYPE_AUTH_' not in es_source and 'es_respond' not in es_source, 'the extension must observe only')

    # Only the ES extension's entitlements source requests the ES client entitlement.
    require(read_config_entitlements('EndpointSecurity.entitlements').get(ENDPOINT_SECURITY_ENTITLEMENT) is True,
            'EndpointSecurity.entitlements does not grant ' + ENDPOINT_SECURITY_ENTITLEMENT)
    for file_name in ('App.entitlements', 'Filter.entitlements'):
        require(ENDPOINT_SECURITY_ENTITLEMENT not in read_config_entitlements(file_name), file_name + ' must not request ' + ENDPOINT_SECURITY_ENTITLEMENT)

    return {
        'bundle': str(app.endpoint_security_bundle),
        'identifier': app.endpoint_security_info['CFBundleIdentifier'],
        'lifecycle_mach_service': app.endpoint_security_info['OpenConnectionLifecycleServiceName'],
        'client_calls': ENDPOINT_SECURITY_CLIENT_CALLS,
        'subscribed_events': ENDPOINT_SECURITY_SUBSCRIBED_EVENTS,
        'entitlement': ENDPOINT_SECURITY_ENTITLEMENT + ' (source file only; cannot run without it)',
    }


# ---------------------------------------------------------------------------------------------------------------------
# Telemetry, geolocation and the daemon settings
# ---------------------------------------------------------------------------------------------------------------------

def check_telemetry_and_geo_symbols(app, artifacts):
    """The DNS dashboard and log producer live in the filter; the geolocation database, its monthly updater and the DNS
    telemetry hub in the daemon, which also carries the licence-required attribution."""
    filter_symbols = app.all_symbols('filter')
    for name in FILTER_TELEMETRY_SYMBOLS:
        require(name in filter_symbols, 'the filter extension lacks ' + name)
    daemon_symbols = app.all_symbols('daemon')
    for name in DAEMON_GEO_AND_TELEMETRY_SYMBOLS:
        require(name in daemon_symbols, 'the daemon lacks ' + name)
    require('libcompression' in artifacts['daemon']['libraries'], 'the daemon must link libcompression (gunzip of the monthly dataset)')
    daemon_bytes = app.binary_bytes('daemon')
    require(GEO_ATTRIBUTION.encode() in daemon_bytes, 'the licence-required attribution text is not in the daemon')
    require(GEO_DOWNLOAD_HOST.encode() in daemon_bytes, 'the daemon does not contain the download host ' + GEO_DOWNLOAD_HOST)


def check_attribution_resource(app):
    """The attribution text ships as an app resource."""
    attribution = app.path / 'Contents/Resources/ATTRIBUTION.txt'
    require(attribution.is_file() and GEO_ATTRIBUTION in attribution.read_text() and 'CC BY 4.0' in attribution.read_text(),
            str(attribution) + ' is missing or lacks the DB-IP attribution and the CC BY 4.0 licence')


def geo_seed_in_bundle(app):
    return app.path / 'Contents/Library/LaunchServices/geoip.ocgeo'


def check_geo_seed(app):
    """When the repository has a geolocation database, the bundle carries the same file next to the daemon."""
    seed = geo_seed_in_bundle(app)
    geo_source = REPOSITORY_DIRECTORY / 'geo-lookup' / 'Data' / 'geoip.ocgeo'
    if geo_source.is_file():
        require(seed.is_file() and seed.stat().st_size == geo_source.stat().st_size, 'the geolocation seed is missing from the bundle')
        require(seed.read_bytes()[:8] == GEO_SEED_MAGIC, 'the geolocation seed does not start with ' + GEO_SEED_MAGIC.decode())


def daemon_default_settings(app, signed_team):
    """The settings the built daemon would write on a new Mac, printed by itself and then validated by itself (no Keychain access, no
    listeners, nothing registered). These are the only runs of a built binary."""
    daemon = str(app.binaries['daemon'])
    team = signed_team or IDENTITIES['team']['placeholder']
    printed = subprocess.run([daemon, '--default-settings', team], capture_output=True, text=True, timeout=60)
    require(printed.returncode == 0, 'the daemon does not print its default settings: ' + printed.stderr)
    scratch = pathlib.Path(tempfile.mkdtemp(prefix='oc-verify-'))
    try:
        settings_copy = scratch / 'settings.json'
        settings_copy.write_text(printed.stdout)
        settings_copy.chmod(0o600)
        checked = subprocess.run([daemon, '--validate-settings', str(settings_copy)], capture_output=True, text=True, timeout=60)
        require(checked.returncode == 0 and 'Settings valid' in checked.stdout, 'the daemon rejects its own default settings: ' + checked.stderr)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    settings = json.loads(printed.stdout)
    require(settings['providerTeam'] == settings['agentTeam'] == settings['lifecycleTeam'] == team,
            'the default settings do not name the team ' + team + ' for the provider, agent and lifecycle roles')
    return settings


def check_daemon_default_settings(app, settings):
    """The daemon's default settings agree with the launchd job, the three pinned roles, the Info.plists and identities.json."""
    es_info = app.endpoint_security_info
    has_es = app.has_endpoint_security

    require(settings['providerBundleIdentifier'] == app.filter_info['CFBundleIdentifier']
            and settings['agentBundleIdentifier'] == app.app_info['CFBundleIdentifier']
            and (not has_es or settings['lifecycleBundleIdentifier'] == es_info['CFBundleIdentifier']),
            'daemon settings and Info.plists disagree on the provider, agent or lifecycle bundle identifier')
    require({settings['providerMachService'], settings['agentMachService'], settings['lifecycleMachService']} == set(app.launchd_job['MachServices']),
            'daemon settings and launchd job disagree on Mach services')
    require(settings['providerMachService'] == app.filter_info['OpenConnectionPolicyServiceName']
            and (not has_es or settings['lifecycleMachService'] == es_info['OpenConnectionLifecycleServiceName']),
            'daemon settings and extension Info.plists disagree on the provider or lifecycle Mach service')
    require(app.launchd_job['ProgramArguments'][1:] == DAEMON_SETTINGS_ARGUMENTS,
            'the launchd job does not pass --settings ' + DAEMON_SETTINGS_PATH)
    # The command line tool in Contents/Helpers is the agent listener's second accepted identity.
    require(settings['cliBundleIdentifier'] == COMMAND_LINE_BUNDLE_IDENTIFIER and settings['agentBundleIdentifier'] != COMMAND_LINE_BUNDLE_IDENTIFIER,
            'daemon settings must name ' + COMMAND_LINE_BUNDLE_IDENTIFIER + ' as a second agent identity, distinct from the app')
    require(settings['configurationPath'].startswith(IDENTITIES['paths']['dataDirectory'] + '/')
            and settings['keychainAccount'] == IDENTITIES['keychain']['account'],
            'daemon settings and identities.json disagree on the data folder or the Keychain account')


def geolocation_report(app):
    """The "geolocation" report."""
    seed = geo_seed_in_bundle(app)
    return {
        'seed_in_bundle': seed.is_file(),
        'seed_bytes': seed.stat().st_size if seed.is_file() else None,
        'attribution': GEO_ATTRIBUTION,
        'download_host': GEO_DOWNLOAD_HOST,
    }


# ---------------------------------------------------------------------------------------------------------------------
# Localisation, embedded identity, whole-bundle signature
# ---------------------------------------------------------------------------------------------------------------------

def check_german_localization(app):
    """The app's string catalog is compiled into the bundle with the German table. Returns the "localization" report."""
    strings = app.path / 'Contents/Resources/de.lproj/Localizable.strings'
    require(strings.is_file(), 'the compiled German localisation is missing')
    try:
        table = plistlib.loads(strings.read_bytes())
    except Exception:
        # plistlib cannot read every .strings format Xcode writes; plutil can convert them all.
        table = json.loads(tool_output(['plutil', '-convert', 'json', '-o', '-', str(strings)]))
    require(len(table) >= MINIMUM_GERMAN_ENTRIES, 'German table has only %d entries' % len(table))
    return {'de_entries': len(table), 'path': str(strings)}


def check_app_icon(app):
    """The app has its icon, in the form today's macOS draws and in the one older versions read."""
    require(app.app_info.get('CFBundleIconName') == 'AppIcon', 'the app Info.plist names no icon')
    for name in ('Assets.car', 'AppIcon.icns'):
        require((app.path / 'Contents/Resources' / name).is_file(), 'the app icon is missing: ' + name)


def check_daemon_embedded_info_plist(app):
    """The daemon carries its identity plist in a __info_plist section (read without running it)."""
    load_commands = tool_output(['otool', '-l', str(app.binaries['daemon'])])
    require('sectname __info_plist' in load_commands, 'the daemon has no embedded __info_plist section')


def check_signed_bundle(app, signed_team):
    """In signed mode: the plists name the signing team and the whole bundle verifies strictly."""
    require(app.app_info['OpenConnectionSigningTeam'] == signed_team and app.filter_info['OpenConnectionPolicyTeamIdentifier'] == signed_team,
            'the app or filter Info.plist does not name the signing team ' + signed_team)
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app.path)], check=True)


# ---------------------------------------------------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------------------------------------------------

def parse_arguments():
    parser = argparse.ArgumentParser()
    parser.add_argument('app', type=pathlib.Path)
    parser.add_argument('--signed-team')
    return parser.parse_args()


def verify(app_path, signed_team):
    """Run every check in order and return the report. The order is fixed so the first failure is reported."""
    app = BuiltApp(app_path)
    check_bundle_identities(app)
    check_filter_mach_service_group(app)
    check_filter_providers(app)
    check_filter_daemon_pins(app)
    app.load_launchd_job()
    check_launchd_job(app)
    if app.has_endpoint_security:
        check_endpoint_security_info(app)
    app.locate_binaries()

    report = {
        'dns_proxy': {
            'provider_slot': DNS_PROXY_PROVIDER_SLOT,
            'provider_class': 'OpenConnectionDNSProxyProvider',
            'entitlement': 'dns-proxy-systemextension (source file, unsigned build does not apply it)',
        },
        'app': str(app.path),
        'mode': 'developer-signed validation' if signed_team else 'unsigned/linker-adhoc layout only',
        'artifacts': {},
        'limitations': LIMITATIONS,
    }
    report['artifacts'] = inspect_binaries(app, signed_team)
    artifacts = report['artifacts']

    check_filter_provider_symbols(app)
    check_filter_links_network_frameworks(artifacts)
    check_dns_settings_key(app)
    check_resolver_linked(app)
    check_dns_proxy_core_linked(app)
    report['dns_exceptions'] = check_dns_exception_symbols(app)
    check_traffic_stats_resources(app)
    check_host_configures_dns_proxy(app)
    check_network_extension_entitlement_sources()
    if app.has_endpoint_security:
        report['endpoint_security'] = check_endpoint_security(app, artifacts)
    else:
        report['endpoint_security'] = {'bundle': None, 'note': 'built with --no-endpoint-security'}

    check_telemetry_and_geo_symbols(app, artifacts)
    check_attribution_resource(app)
    check_geo_seed(app)
    report['daemon_default_settings'] = daemon_default_settings(app, signed_team)
    check_daemon_default_settings(app, report['daemon_default_settings'])
    report['geolocation'] = geolocation_report(app)
    report['localization'] = check_german_localization(app)
    check_app_icon(app)
    check_daemon_embedded_info_plist(app)
    if signed_team:
        check_developer_switches(app.binary_bytes('app'), artifacts['app']['signature'])
        check_signed_bundle(app, signed_team)
    return report


def main():
    arguments = parse_arguments()
    try:
        report = verify(arguments.app, arguments.signed_team)
    except VerificationFailed as failure:
        print('verify.py: check failed: ' + str(failure), file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as error:
        print('verify.py: check failed: ' + ' '.join(error.cmd) + ' exited with status ' + str(error.returncode), file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    return 0


if __name__ == '__main__':
    sys.exit(main())
