#!/usr/bin/env python3
"""Generate the OpenConnection Xcode project and the configuration files it builds from.

The script writes, relative to this folder:

- Config/: the five Info.plists, the three entitlements files and the launchd job
  (named by identities.json);
- project.json: the XcodeGen spec, which `xcodegen` turns into OpenConnection.xcodeproj;
- the native copy phases that embed the extensions, the daemon and the command line tool, patched into
  OpenConnection.xcodeproj/project.pbxproj after XcodeGen has written it;
- OpenConnection.xcworkspace/contents.xcworkspacedata.

With --output-directory (hidden from --help, used by the deployment tests) it writes only Config/ and project.json,
into that folder, and runs nothing else.

These files decide what the shipped firewall trusts: bundle identifiers, Mach service names, the team the
daemon pins, and the entitlements. A one-character change here changes who the daemon accepts, so every name
comes from identities.json, the one file that verify.py, uninstall-local.sh and check.py read as well.

The script never signs, installs, registers the daemon or activates an extension. build.py runs it before
xcodebuild. It uses the Python standard library only, because the build machine has a stock python3.
"""
import argparse
import hashlib
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
CONFIG_DIRECTORY = ROOT / 'Config'
PROJECT_SPEC_PATH = ROOT / 'project.json'
PROJECT_FILE_PATH = ROOT / 'OpenConnection.xcodeproj/project.pbxproj'
WORKSPACE_DIRECTORY = ROOT / 'OpenConnection.xcworkspace'
# The monthly geolocation database is optional (it is built separately, see geo-lookup/README.md). When it exists it
# ships next to the daemon as the first-run seed.
GEO_SEED_PATH = ROOT.parent / 'geo-lookup/Data/geoip.ocgeo'

# Every bundle identifier, Mach service, launchd label, App Group and Keychain name comes from identities.json, the one source
# that verify.py, uninstall-local.sh and check.py read too.
IDENTITIES_PATH = ROOT / 'identities.json'
IDENTITIES = json.loads(IDENTITIES_PATH.read_text())
APP_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['app']
FILTER_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['filter']
ENDPOINT_SECURITY_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['endpointSecurity']
DAEMON_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['daemon']
COMMAND_LINE_BUNDLE_IDENTIFIER = IDENTITIES['bundleIdentifiers']['cli']
MODULE_BUNDLE_IDENTIFIER_PREFIX = IDENTITIES['bundleIdentifiers']['modulePrefix']
PROVIDER_MACH_SERVICE = IDENTITIES['machServices']['provider']
AGENT_MACH_SERVICE = IDENTITIES['machServices']['agent']
LIFECYCLE_MACH_SERVICE = IDENTITIES['machServices']['lifecycle']
LAUNCHD_LABEL = IDENTITIES['launchd']['label']
LAUNCHD_PLIST_NAME = IDENTITIES['launchd']['plist']
APP_GROUP = IDENTITIES['appGroup']
FILTER_NETWORK_EXTENSION_MACH_SERVICE = IDENTITIES['filterMachService']

MINIMUM_MACOS_VERSION = '15.4'
MARKETING_VERSION = '0.1.1'
TEAM_PATTERN = IDENTITIES['team']['pattern']
DATA_DIRECTORY = IDENTITIES['paths']['dataDirectory']
SYSTEM_EXTENSIONS_INSTALL_PATH = '$(CONTENTS_FOLDER_PATH)/Library/SystemExtensions'

SUCCESS_MESSAGE = 'Generated native source-backed project; no signing, installation, daemon registration or activation performed.'


class GenerationError(Exception):
    """The generated project could not be written as expected."""


# ---------------------------------------------------------------------------------------------------------------------
# Command line
# ---------------------------------------------------------------------------------------------------------------------

# The build number is CFBundleVersion of every bundle, and it has one owner: this definition.
#
# - macOS replaces an installed system extension only when CFBundleVersion increases, comparing it one dot-separated integer at a
#   time. A single integer keeps that comparison trivial, and it must stay above the first integer of any build installed before
#   (some had the dotted 'YYYYMMDD.HHMM' form, with a first integer of up to 20261028).
# - The updater (OpenConnectionUpdater BundleInfo.read) reads CFBundleVersion as one integer and compares builds as integers, so a dotted
#   value makes the running app unupdatable.
# - The largest accepted value is the largest 32-bit signed integer, so no consumer that parses it as a 32-bit integer overflows.
#
# build.py passes build_number_from(now): whole minutes since the Unix epoch, about 29.9 million in 2026, which fits until the year 6000.
MAXIMUM_BUILD_NUMBER = 2**31 - 1


def build_number_from(moment):
    """The build number for `moment`, a timezone-aware datetime: whole minutes since the Unix epoch, as text."""
    return str(int(moment.timestamp()) // 60)


def is_valid_build_number(text):
    """True when `text` is one integer from 1 to MAXIMUM_BUILD_NUMBER with no sign, no leading zero and no dot."""
    return re.fullmatch(r'[1-9][0-9]{0,9}', text) is not None and int(text) <= MAXIMUM_BUILD_NUMBER


def build_argument_parser():
    """Return the parser for the command line that build.py and the README use.

    The options carry no help text on purpose: `--help` output is part of the interface and stays as it was.
    """
    parser = argparse.ArgumentParser()
    parser.add_argument('--team')
    parser.add_argument('--identity')
    parser.add_argument('--app-profile')
    parser.add_argument('--filter-profile')
    parser.add_argument('--endpoint-security-profile')
    # development: Apple Development certificate, Xcode-managed profiles (xcodebuild -allowProvisioningUpdates), the
    # development NetworkExtension entitlement values; for local testing only. developer-id: the distribution form
    # with manual profiles.
    parser.add_argument('--signing', choices=['none', 'development', 'developer-id'], default='none')
    # With --signing development: the archive that `xcodebuild -exportArchive` signs again with Developer ID, so without developer switches.
    parser.add_argument('--distribution', action='store_true')
    # Leave out the Endpoint Security extension (its entitlement needs Apple's separate approval).
    parser.add_argument('--no-endpoint-security', action='store_true')
    # macOS replaces an installed system extension only when CFBundleVersion increases; build.py passes build_number_from(now).
    parser.add_argument('--build-number', default='1')
    # Tests: write Config/ and project.json into this folder and stop, with no XcodeGen run and no project patch.
    # Hidden from --help, which stays as it was.
    parser.add_argument('--output-directory', type=Path, help=argparse.SUPPRESS)
    return parser


def validate_arguments(parser, arguments):
    """Reject option combinations the build cannot use. `parser.error` prints usage and exits with status 2."""
    if not is_valid_build_number(arguments.build_number):
        parser.error('--build-number must be one integer from 1 to ' + str(MAXIMUM_BUILD_NUMBER) + ' (no dots): the updater reads it as an integer')
    if arguments.signing == 'development' and not arguments.team:
        parser.error('--signing development requires --team')
    if arguments.team and not re.fullmatch(TEAM_PATTERN, arguments.team):
        parser.error('--team must be the actual ten-character developer team ID')


# ---------------------------------------------------------------------------------------------------------------------
# Info.plists
# ---------------------------------------------------------------------------------------------------------------------

def common_bundle_info(build_number):
    """Keys every bundle and tool shares. CFBundleVersion is the build number macOS compares on replacement."""
    return {
        'CFBundleDevelopmentRegion': 'en',
        'CFBundleVersion': build_number,
        'CFBundleShortVersionString': MARKETING_VERSION,
        'LSMinimumSystemVersion': MINIMUM_MACOS_VERSION,
    }


def app_info(build_number):
    """Info.plist of the app. OpenConnectionSigningTeam lets the app read its own signing team at run time."""
    info = common_bundle_info(build_number)
    info.update({
        'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)',
        'CFBundleName': 'OpenConnection',
        'CFBundleExecutable': '$(EXECUTABLE_NAME)',
        'CFBundlePackageType': 'APPL',
        # `app/Resources/AppIcon.icon`, as the asset compiler names it: in Assets.car, and in AppIcon.icns for older versions of macOS.
        'CFBundleIconName': 'AppIcon',
        'CFBundleIconFile': 'AppIcon',
        'CFBundleLocalizations': ['en', 'de'],
        'NSHighResolutionCapable': True,
        # The app waits in the menu bar all day. macOS's space-saving allocator took it from 25 to 18 MB there, and from 194 to 118 with Home open.
        'LSEnvironment': {'MallocSpaceEfficient': '1'},
        # `DeepLink.scheme`: links such as openconnection://monitor open the app.
        'CFBundleURLTypes': [{
            'CFBundleURLName': '$(PRODUCT_BUNDLE_IDENTIFIER)',
            'CFBundleURLSchemes': ['openconnection'],
            'CFBundleTypeRole': 'Viewer',
        }],
        # What the app's own windows hand each other (`UTType.openConnectionItem`), and the marks that tell what it is and which list it left.
        'UTExportedTypeDeclarations': [{
            'UTTypeIdentifier': identifier,
            'UTTypeDescription': 'OpenConnection item',
            'UTTypeConformsTo': ['public.data'],
            'UTTypeTagSpecification': {},
        } for identifier in IDENTITIES['dragTypes'].values()],
        'NSSystemExtensionUsageDescription': 'OpenConnection needs its network filter to apply your application connection rules.',
        'OpenConnectionSigningTeam': '$(OPENCONNECTION_TEAM_ID)',
    })
    return info


def filter_info(build_number):
    """Info.plist of the network filter system extension.

    It declares both NetworkExtension providers (content filter and DNS proxy), the Mach service it listens on, and
    the daemon identity (team, bundle identifier, service name) it accepts policy decisions from.
    """
    info = common_bundle_info(build_number)
    info.update({
        'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)',
        'CFBundleName': 'OpenConnection Filter',
        # macOS refuses a network-extension-category system extension whose own Info.plist lacks this key.
        'NSSystemExtensionUsageDescription': 'Applies your OpenConnection rules to network connections and DNS lookups.',
        'CFBundleExecutable': '$(EXECUTABLE_NAME)',
        'CFBundlePackageType': 'SYSX',
        'NetworkExtension': {
            'NEMachServiceName': FILTER_NETWORK_EXTENSION_MACH_SERVICE,
            'NEProviderClasses': {
                'com.apple.networkextension.filter-data': 'OpenConnectionXPCFilterDataProvider',
                'com.apple.networkextension.dns-proxy': 'OpenConnectionDNSProxyProvider',
            },
        },
        'OpenConnectionPolicyServiceName': PROVIDER_MACH_SERVICE,
        'OpenConnectionPolicyTeamIdentifier': '$(OPENCONNECTION_TEAM_ID)',
        'OpenConnectionPolicyBundleIdentifier': DAEMON_BUNDLE_IDENTIFIER,
    })
    return info


def endpoint_security_info(build_number):
    """Info.plist of the Endpoint Security system extension: no network providers, its own lifecycle Mach role."""
    info = common_bundle_info(build_number)
    info.update({
        'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)',
        'CFBundleName': 'OpenConnection Endpoint Security',
        'NSSystemExtensionUsageDescription': 'Tells OpenConnection when programs start and stop, so rules follow the right process.',
        'CFBundleExecutable': '$(EXECUTABLE_NAME)',
        'CFBundlePackageType': 'SYSX',
        'NSEndpointSecurityEarlyBoot': False,
        'NSEndpointSecurityRebootRequired': False,
        'OpenConnectionLifecycleServiceName': LIFECYCLE_MACH_SERVICE,
        'OpenConnectionPolicyTeamIdentifier': '$(OPENCONNECTION_TEAM_ID)',
        'OpenConnectionPolicyBundleIdentifier': DAEMON_BUNDLE_IDENTIFIER,
    })
    return info


def daemon_info(build_number):
    """Info.plist embedded in the policy daemon binary (it is a tool, so the plist lives in a __info_plist section)."""
    info = common_bundle_info(build_number)
    info.update({
        'CFBundleIdentifier': DAEMON_BUNDLE_IDENTIFIER,
        'CFBundleName': 'OpenConnection policy service',
        'CFBundleExecutable': 'openconnection-daemon',
    })
    return info


def command_line_tool_info(build_number):
    """Info.plist embedded in the command line tool.

    The tool ships inside the app (Contents/Helpers/openconnection) with its own identifier, which the daemon's agent
    pin also accepts.
    """
    info = common_bundle_info(build_number)
    info.update({
        'CFBundleIdentifier': COMMAND_LINE_BUNDLE_IDENTIFIER,
        'CFBundleName': 'openconnection',
        'CFBundleExecutable': 'openconnection',
    })
    return info


# ---------------------------------------------------------------------------------------------------------------------
# Entitlements and the launchd job
# ---------------------------------------------------------------------------------------------------------------------

def network_extension_entitlement_values(signing):
    """Apple Development profiles grant the plain NetworkExtension values; Developer ID profiles grant the
    -systemextension forms."""
    if signing == 'development':
        return ['content-filter-provider', 'dns-proxy']
    return ['content-filter-provider-systemextension', 'dns-proxy-systemextension']


def application_groups():
    """App Groups of the app and the filter.

    NetworkExtension requires the provider's NEMachServiceName to start with one of its App Groups; the team-prefixed
    group $(TeamIdentifierPrefix)local.openconnection covers $(TeamIdentifierPrefix)local.openconnection.filter.
    """
    return [APP_GROUP]


def app_entitlements(signing):
    """The app may install system extensions and configure the filter and DNS proxy."""
    return {
        'com.apple.developer.system-extension.install': True,
        'com.apple.developer.networking.networkextension': network_extension_entitlement_values(signing),
        'com.apple.security.application-groups': application_groups(),
    }


def filter_entitlements(signing):
    """The filter extension provides the content filter and the DNS proxy, unsandboxed."""
    return {
        'com.apple.developer.networking.networkextension': network_extension_entitlement_values(signing),
        'com.apple.security.app-sandbox': False,
        'com.apple.security.application-groups': application_groups(),
    }


def endpoint_security_entitlements():
    """The Endpoint Security extension is an ES client and nothing else."""
    return {
        'com.apple.developer.endpoint-security.client': True,
        'com.apple.security.app-sandbox': False,
    }


def launchd_job():
    """The SMAppService daemon descriptor: where the daemon binary sits in the app, its settings path, and the three
    Mach services it listens on (filter provider, app agent, Endpoint Security lifecycle)."""
    return {
        'Label': LAUNCHD_LABEL,
        'BundleProgram': 'Contents/Library/LaunchServices/openconnection-daemon',
        'ProgramArguments': ['openconnection-daemon', '--settings', DATA_DIRECTORY + '/settings.json'],
        'MachServices': {
            PROVIDER_MACH_SERVICE: True,
            AGENT_MACH_SERVICE: True,
            LIFECYCLE_MACH_SERVICE: True,
        },
        'ProcessType': 'Interactive',
        # The service runs all day after a start that reads whole lists and the history. macOS's space-saving allocator packs what stays more
        # tightly, so fewer half-empty pages of that start remain.
        'EnvironmentVariables': {'MallocSpaceEfficient': '1'},
        'KeepAlive': {'SuccessfulExit': False},
        # Without it launchd starts a job at most every 10 seconds, so a second crash would leave the filter without its service for that long. A
        # service that keeps ending early slows itself down (daemon-host/Sources/DaemonHost/StartGuard.swift).
        'ThrottleInterval': 2,
        # The service writes what is left when it ends, and deletes its data after an uninstall that asked for it. launchd kills it after 20
        # seconds otherwise.
        'ExitTimeOut': 60,
    }


# ---------------------------------------------------------------------------------------------------------------------
# Writing Config/
# ---------------------------------------------------------------------------------------------------------------------

def write_plist(config_directory, file_name, value):
    """Write one XML property list into Config/ with sorted keys, so the output does not depend on dict order."""
    (config_directory / file_name).write_bytes(plistlib.dumps(value, sort_keys=True))


def write_config_files(config_directory, build_number, signing):
    """Write every file in Config/, creating the folder (it is git-ignored, so a fresh clone has none). The Endpoint
    Security files are written even when that extension is left out."""
    config_directory.mkdir(parents=True, exist_ok=True)
    write_plist(config_directory, 'AppInfo.plist', app_info(build_number))
    write_plist(config_directory, 'FilterInfo.plist', filter_info(build_number))
    write_plist(config_directory, 'EndpointSecurityInfo.plist', endpoint_security_info(build_number))
    write_plist(config_directory, 'DaemonInfo.plist', daemon_info(build_number))
    write_plist(config_directory, 'CLIInfo.plist', command_line_tool_info(build_number))

    write_plist(config_directory, 'App.entitlements', app_entitlements(signing))
    write_plist(config_directory, 'Filter.entitlements', filter_entitlements(signing))
    write_plist(config_directory, 'EndpointSecurity.entitlements', endpoint_security_entitlements())
    write_plist(config_directory, LAUNCHD_PLIST_NAME, launchd_job())


# ---------------------------------------------------------------------------------------------------------------------
# XcodeGen spec: static framework modules
# ---------------------------------------------------------------------------------------------------------------------
# Xcode 27's local Swift-package resolver failed to bind these local products in this environment, so the same,
# unchanged package source directories are compiled as native static framework modules. The SwiftPM manifests and
# tests stay canonical and untouched.

# (module name, source directory relative to this folder, modules it depends on). The order is the target order in
# project.json and the order of the app's dependencies.
MODULES = [
    ('Clocks', '../ports/Sources/Clocks', []),
    ('FileSystemPort', '../ports/Sources/FileSystemPort', []),
    ('HTTPTransport', '../ports/Sources/HTTPTransport', []),
    ('GroupMembershipPort', '../ports/Sources/GroupMembershipPort', []),
    ('AuditTokenSupport', '../process-identity/Sources/AuditTokenSupport', []),
    ('PolicyCore', '../policy-core/Sources/PolicyCore', []),
    ('ProcessIdentityBoundary', '../process-identity/Sources/ProcessIdentityBoundary', ['AuditTokenSupport', 'Clocks']),
    ('TrafficStats', '../traffic-stats/Sources/TrafficStats', ['Clocks', 'FileSystemPort']),
    ('SubscriptionUpdater', '../subscription-updater/Sources/SubscriptionUpdater', ['PolicyCore', 'Clocks', 'FileSystemPort', 'HTTPTransport']),
    ('PolicyWire', '../policy-wire/Sources/PolicyWire', ['PolicyCore', 'ProcessIdentityBoundary']),
    ('PolicyService', '../policy-service/Sources/PolicyService', [
        'PolicyWire', 'PolicyCore', 'ProcessIdentityBoundary', 'TrafficStats', 'Clocks', 'FileSystemPort',
        'GroupMembershipPort',
    ]),
    ('AgentClient', '../policy-wire/Sources/AgentClient', ['PolicyWire', 'PolicyCore', 'ProcessIdentityBoundary']),
    ('OpenConnectionUpdater', '../app-updater/Sources/OpenConnectionUpdater', ['Clocks', 'FileSystemPort', 'HTTPTransport']),
    ('OpenConnectionKit', '../app/Sources/OpenConnectionKit', [
        'AgentClient', 'PolicyCore', 'PolicyWire', 'ProcessIdentityBoundary', 'TrafficStats',
        'OpenConnectionUpdater', 'GeoLookup', 'Clocks', 'FileSystemPort',
    ]),
    ('GeoLookup', '../geo-lookup/Sources/GeoLookup', ['Clocks', 'FileSystemPort']),
    ('DaemonHost', '../daemon-host/Sources/DaemonHost', [
        'PolicyCore', 'PolicyWire', 'PolicyService', 'SubscriptionUpdater', 'GeoLookup', 'ProcessIdentityBoundary',
        'TrafficStats', 'Clocks', 'FileSystemPort', 'HTTPTransport', 'GroupMembershipPort',
    ]),
    ('DNSResolver', '../dns-resolver/Sources/DNSResolver', ['PolicyCore', 'Clocks']),
    ('DNSProxyCore', '../filter-platform/DNSProxyCore', ['PolicyCore', 'PolicyWire', 'DNSResolver', 'Clocks']),
    ('OpenConnectionCLI', '../cli/Sources/OpenConnectionCLI', ['AgentClient', 'PolicyCore', 'PolicyWire', 'TrafficStats', 'Clocks']),
]

# System libraries and frameworks a module links in addition to other modules.
MODULE_SDK_DEPENDENCIES = {
    'AuditTokenSupport': ['libbsm.tbd', 'Security.framework'],
    'DaemonHost': ['Security.framework', 'LocalAuthentication.framework'],
    'GeoLookup': ['libcompression.tbd'],
}

# Modules each executable links, in link order. The app links every module except the command line module.
COMMAND_LINE_MODULES = [
    'OpenConnectionCLI', 'AgentClient', 'PolicyCore', 'PolicyWire', 'ProcessIdentityBoundary', 'TrafficStats', 'AuditTokenSupport', 'Clocks',
    'FileSystemPort',
]
FILTER_MODULES = [
    'DNSProxyCore', 'PolicyCore', 'PolicyWire', 'ProcessIdentityBoundary', 'TrafficStats', 'AuditTokenSupport', 'DNSResolver', 'Clocks',
    'FileSystemPort',
]
DAEMON_MODULES = [
    'DaemonHost', 'PolicyCore', 'PolicyWire', 'PolicyService', 'ProcessIdentityBoundary', 'TrafficStats',
    'SubscriptionUpdater', 'AuditTokenSupport', 'GeoLookup', 'Clocks', 'FileSystemPort', 'HTTPTransport', 'GroupMembershipPort',
]
ENDPOINT_SECURITY_MODULES = [
    'PolicyCore', 'PolicyWire', 'ProcessIdentityBoundary', 'TrafficStats', 'AuditTokenSupport', 'Clocks', 'FileSystemPort',
]


def module_dependency(module_name):
    """A statically linked dependency on one of the framework modules."""
    return {'target': module_name, 'embed': False, 'link': True}


def build_only_dependency(target_name):
    """A target that must be built first but is neither linked nor embedded (the copy phases embed it)."""
    return {'target': target_name, 'embed': False, 'link': False}


def sdk_dependency(library_name):
    """A system library or framework from the SDK."""
    return {'sdk': library_name}


def module_sources(module_name, source_directory):
    """Source entries of one module. Two modules need more than their package directory."""
    if module_name == 'AuditTokenSupport':
        # A C module: list the implementation and the public header explicitly.
        return [
            {'path': source_directory + '/AuditTokenSupport.c'},
            {'path': source_directory + '/include/AuditTokenSupport.h', 'headerVisibility': 'public'},
        ]
    if module_name == 'TrafficStats':
        # Bundle.module for a SwiftPM-resource target, which this Xcode build does not synthesise.
        return [{'path': source_directory}, {'path': 'Sources/TrafficStatsBundleShim.swift'}]
    return [{'path': source_directory}]


def module_target(module_name, source_directory, module_dependencies):
    """XcodeGen target for one static framework module."""
    settings = {
        'PRODUCT_BUNDLE_IDENTIFIER': MODULE_BUNDLE_IDENTIFIER_PREFIX + module_name,
        'PRODUCT_MODULE_NAME': module_name,
        'MACH_O_TYPE': 'staticlib',
        'DEFINES_MODULE': 'YES',
        'GENERATE_INFOPLIST_FILE': 'YES',
        'SKIP_INSTALL': 'YES',
    }

    dependencies = [module_dependency(name) for name in module_dependencies]
    for library_name in MODULE_SDK_DEPENDENCIES.get(module_name, []):
        dependencies.append(sdk_dependency(library_name))

    return {
        'type': 'framework',
        'platform': 'macOS',
        'sources': module_sources(module_name, source_directory),
        'settings': {'base': settings},
        'dependencies': dependencies,
    }


# ---------------------------------------------------------------------------------------------------------------------
# XcodeGen spec: the app, the extensions and the tools
# ---------------------------------------------------------------------------------------------------------------------

# A release carries no symbols of its own: they are half of every executable. The .dSYM next to the app keeps them, for crash reports and
# for verify.py.
RELEASE_BUILD_SETTINGS = {'DEPLOYMENT_POSTPROCESSING': 'YES', 'STRIP_INSTALLED_PRODUCT': 'YES', 'STRIP_STYLE': 'all', 'STRIP_SWIFT_SYMBOLS': 'YES'}

# Compiles in the app's developer switches (the OPENCONNECTION_* variables) and its demonstration content, and lets the daemon work with settings
# from any path. Every Debug build has it, and every build signed for development. A distribution build (Release, signed for Developer ID or not
# at all) must not.
DEVELOPMENT_CONDITION = 'OPENCONNECTION_DEVELOPMENT'


def configuration_settings(signing, distribution=False):
    """The project-wide settings that differ between Debug and Release."""
    conditions = '$(inherited) ' + DEVELOPMENT_CONDITION
    release = dict(RELEASE_BUILD_SETTINGS)
    if signing == 'development' and not distribution:
        release['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = conditions
    # XcodeGen's own value for Debug is DEBUG, which setting the key replaces.
    return {'Debug': {'SWIFT_ACTIVE_COMPILATION_CONDITIONS': conditions + ' DEBUG'}, 'Release': release}


def shared_build_settings(arguments, team):
    """Project-wide build settings. Development signing switches to Xcode-managed (automatic) signing."""
    settings = {
        'MACOSX_DEPLOYMENT_TARGET': MINIMUM_MACOS_VERSION,
        'SWIFT_VERSION': '6.0',
        'ENABLE_HARDENED_RUNTIME': 'YES',
        'ENABLE_DEBUG_DYLIB': 'NO',
        'REGISTER_APP_WITH_LAUNCH_SERVICES': 'NO',
        'CODE_SIGN_STYLE': 'Automatic' if arguments.signing == 'development' else 'Manual',
        'DEVELOPMENT_TEAM': team,
        'OPENCONNECTION_TEAM_ID': team,
        'GENERATE_INFOPLIST_FILE': 'NO',
        'CLANG_MODULE_CACHE_PATH': '$(PROJECT_DIR)/build/ModuleCache',
        'SWIFT_MODULE_CACHE_PATH': '$(PROJECT_DIR)/build/ModuleCache',
    }
    if arguments.signing == 'developer-id':
        # Apple's notary service refuses a program without a secure timestamp, and one that lets a debugger attach.
        settings['OTHER_CODE_SIGN_FLAGS'] = '--timestamp'
        settings['CODE_SIGN_INJECT_BASE_ENTITLEMENTS'] = 'NO'
    # An explicit --identity wins over the development default.
    if arguments.identity:
        settings['CODE_SIGN_IDENTITY'] = arguments.identity
    elif arguments.signing == 'development':
        settings['CODE_SIGN_IDENTITY'] = 'Apple Development'
    return settings


def app_target(arguments, include_endpoint_security, include_geo_seed):
    """The app: the SwiftUI sources, the deployment controller with its ports and platform adapters, the DNS settings conversion and the
    bundled resources. The DNS proxy settings it converts to come from the DNSProxyCore module, which it links like every other module.

    It builds the extensions, the daemon and the tool first; the copy phases patched in later embed them.
    """
    sources = [
        {'path': '../app/Sources/OpenConnectionApp'},
        {'path': 'Sources/DeploymentController.swift'},
        {'path': 'Sources/DeploymentPorts.swift'},
        {'path': 'Sources/DeploymentPlatform.swift'},
        {'path': 'Sources/DeploymentActivator.swift'},
        {'path': 'Sources/DeploymentSupport.swift'},
        {'path': 'Sources/DNSSettingsConversion.swift'},
        {'path': '../traffic-stats/Sources/TrafficStats/Resources/public_suffix_list.dat', 'buildPhase': 'resources'},
        {'path': '../traffic-stats/Sources/TrafficStats/Resources/public_suffix_list.source.json', 'buildPhase': 'resources'},
        {'path': '../app/Resources/Localizable.xcstrings', 'buildPhase': 'resources'},
        # An Icon Composer document is a folder that Xcode treats as one file.
        {'path': '../app/Resources/AppIcon.icon', 'type': 'file', 'buildPhase': 'resources'},
        {'path': '../geo-lookup/Data/ATTRIBUTION.txt', 'buildPhase': 'resources'},
        {'path': '../blocklists', 'type': 'folder', 'buildPhase': 'resources'},
    ]
    if include_geo_seed:
        # Listed so the copy phase can find its file reference; it is not copied as a resource.
        sources.append({'path': '../geo-lookup/Data/geoip.ocgeo', 'buildPhase': 'none'})

    settings = {
        'PRODUCT_BUNDLE_IDENTIFIER': APP_BUNDLE_IDENTIFIER,
        'INFOPLIST_FILE': 'Config/AppInfo.plist',
        'CODE_SIGN_ENTITLEMENTS': 'Config/App.entitlements',
        'ENABLE_USER_SCRIPT_SANDBOXING': 'YES',
        'OTHER_SWIFT_FLAGS': '$(inherited) -parse-as-library',
        'ASSETCATALOG_COMPILER_APPICON_NAME': 'AppIcon',
    }
    if arguments.app_profile:
        settings['PROVISIONING_PROFILE_SPECIFIER'] = arguments.app_profile

    app_modules = [name for name, _, _ in MODULES if name != 'OpenConnectionCLI']
    dependencies = [module_dependency(name) for name in app_modules]
    dependencies.append(build_only_dependency('OpenConnectionFilter'))
    dependencies.append(build_only_dependency('OpenConnectionDaemon'))
    dependencies.append(build_only_dependency('OpenConnectionCommandLine'))
    if include_endpoint_security:
        dependencies.append(build_only_dependency('OpenConnectionEndpointSecurity'))
    dependencies.append(sdk_dependency('libbsm.tbd'))

    return {
        'type': 'application',
        'platform': 'macOS',
        'sources': sources,
        'settings': {'base': settings},
        'dependencies': dependencies,
    }


def filter_target(arguments):
    """The network filter system extension: content filter and DNS proxy providers from filter-platform/, the FilterPlatform sources of its
    package; the DNS proxy's logic is the DNSProxyCore module. Swift 5 mode with complete concurrency checking, like the package target.

    XcodeGen names the product from productName, and OSSystemExtensionRequest finds the extension only if its bundle
    is named <bundle identifier>.systemextension, so the product name is the bundle identifier.
    """
    platform_sources = [
        'ClockTimer.swift',
        'CapturedFlow.swift',
        'FailMode.swift',
        'SavedFailMode.swift',
        'DecisionBridge.swift',
        'FlowDecisionTable.swift',
        'FlowNames.swift', 'RecentAnswers.swift',
        'BridgeConnection.swift',
        'FilterDataProvider.swift',
        'XPCDecisionBridge.swift',
        'DNSStoredSettings.swift',
        'DNSSavedSettings.swift',
        'DNSProxySystemResolvers.swift',
        'NetworkChangeWatch.swift',
        'NEDNSFlowIO.swift',
        'XPCDNSObservationSink.swift',
        'XPCDNSServiceRoles.swift',
        'DNSProxyProvider.swift',
        'ReviewedSendables.swift',
    ]
    sources = [{'path': '../filter-platform/' + file_name} for file_name in platform_sources]
    sources.append({'path': 'Sources/FilterMain.swift'})

    settings = {
        'PRODUCT_BUNDLE_IDENTIFIER': FILTER_BUNDLE_IDENTIFIER,
        'PRODUCT_NAME': FILTER_BUNDLE_IDENTIFIER,
        'INFOPLIST_FILE': 'Config/FilterInfo.plist',
        'CODE_SIGN_ENTITLEMENTS': 'Config/Filter.entitlements',
        'SWIFT_VERSION': '5.0',
        'SWIFT_STRICT_CONCURRENCY': 'complete',
        'INSTALL_PATH': SYSTEM_EXTENSIONS_INSTALL_PATH,
        'SKIP_INSTALL': 'YES',
    }
    if arguments.filter_profile:
        settings['PROVISIONING_PROFILE_SPECIFIER'] = arguments.filter_profile

    dependencies = [module_dependency(name) for name in FILTER_MODULES]
    dependencies.append(sdk_dependency('libbsm.tbd'))

    return {
        'type': 'system-extension',
        'platform': 'macOS',
        'sources': sources,
        'settings': {'base': settings},
        'dependencies': dependencies,
        'productName': FILTER_BUNDLE_IDENTIFIER,
    }


def command_line_target():
    """The command line tool. Its main.swift has top-level code; the CLI module is compiled in Swift 6 mode like its
    package."""
    settings = {
        'PRODUCT_NAME': 'openconnection',
        'PRODUCT_BUNDLE_IDENTIFIER': COMMAND_LINE_BUNDLE_IDENTIFIER,
        'INFOPLIST_FILE': 'Config/CLIInfo.plist',
        'CREATE_INFOPLIST_SECTION_IN_BINARY': 'YES',
        'SKIP_INSTALL': 'YES',
    }
    dependencies = [module_dependency(name) for name in COMMAND_LINE_MODULES]
    dependencies.append(sdk_dependency('Security.framework'))
    dependencies.append(sdk_dependency('libbsm.tbd'))

    return {
        'type': 'tool',
        'platform': 'macOS',
        'sources': [{'path': '../cli/Sources/openconnection'}],
        'settings': {'base': settings},
        'dependencies': dependencies,
        'productName': 'openconnection',
    }


def daemon_target():
    """The policy daemon, a command line tool with its Info.plist embedded in the binary."""
    settings = {
        'PRODUCT_NAME': 'openconnection-daemon',
        'PRODUCT_BUNDLE_IDENTIFIER': DAEMON_BUNDLE_IDENTIFIER,
        'INFOPLIST_FILE': 'Config/DaemonInfo.plist',
        'CREATE_INFOPLIST_SECTION_IN_BINARY': 'YES',
        'SKIP_INSTALL': 'YES',
        'OTHER_SWIFT_FLAGS': '$(inherited) -parse-as-library',
    }
    dependencies = [module_dependency(name) for name in DAEMON_MODULES]
    dependencies.append(sdk_dependency('libbsm.tbd'))

    return {
        'type': 'tool',
        'platform': 'macOS',
        'sources': [{'path': '../daemon-host/Sources/OpenConnectionDaemon'}],
        'settings': {'base': settings},
        'dependencies': dependencies,
        'productName': 'openconnection-daemon',
    }


def endpoint_security_target(arguments):
    """The second system extension: Endpoint Security process exec and exit events for the policy service.

    Its sources in endpoint-security/ are compiled directly, like filter-platform/ for the filter, in Swift 6 mode like their package. It links
    EndpointSecurity and the service modules only, and no NetworkExtension.
    """
    platform_sources = [
        'ProcessLifecycleSource.swift',
        'ESEventConversion.swift',
        'EndpointSecurityClient.swift',
        'ProcessLifecycleRelay.swift',
        'XPCLifecycleSender.swift',
        'EndpointSecurityRuntime.swift',
        'ReviewedSendables.swift',
    ]
    sources = [{'path': '../endpoint-security/' + file_name} for file_name in platform_sources]
    sources.append({'path': 'Sources/EndpointSecurityMain.swift'})

    settings = {
        'PRODUCT_BUNDLE_IDENTIFIER': ENDPOINT_SECURITY_BUNDLE_IDENTIFIER,
        'PRODUCT_NAME': ENDPOINT_SECURITY_BUNDLE_IDENTIFIER,
        'INFOPLIST_FILE': 'Config/EndpointSecurityInfo.plist',
        'CODE_SIGN_ENTITLEMENTS': 'Config/EndpointSecurity.entitlements',
        'INSTALL_PATH': SYSTEM_EXTENSIONS_INSTALL_PATH,
        'SKIP_INSTALL': 'YES',
    }
    if arguments.endpoint_security_profile:
        settings['PROVISIONING_PROFILE_SPECIFIER'] = arguments.endpoint_security_profile

    dependencies = [module_dependency(name) for name in ENDPOINT_SECURITY_MODULES]
    dependencies.append(sdk_dependency('libEndpointSecurity.tbd'))
    dependencies.append(sdk_dependency('libbsm.tbd'))

    return {
        'type': 'system-extension',
        'platform': 'macOS',
        'sources': sources,
        'settings': {'base': settings},
        'dependencies': dependencies,
        'productName': ENDPOINT_SECURITY_BUNDLE_IDENTIFIER,
    }


def xcodegen_spec(arguments, team, include_endpoint_security, include_geo_seed):
    """The whole XcodeGen spec. Key order matters: project.json is written without sorting."""
    targets = {
        'OpenConnection': app_target(arguments, include_endpoint_security, include_geo_seed),
        'OpenConnectionFilter': filter_target(arguments),
        'OpenConnectionCommandLine': command_line_target(),
        'OpenConnectionDaemon': daemon_target(),
    }
    for module_name, source_directory, module_dependencies in MODULES:
        targets[module_name] = module_target(module_name, source_directory, module_dependencies)
    if include_endpoint_security:
        targets['OpenConnectionEndpointSecurity'] = endpoint_security_target(arguments)

    return {
        'name': 'OpenConnection',
        'options': {'deploymentTarget': {'macOS': MINIMUM_MACOS_VERSION}, 'createIntermediateGroups': True},
        'settings': {'base': shared_build_settings(arguments, team), 'configs': configuration_settings(arguments.signing, arguments.distribution)},
        'targets': targets,
        'schemes': {
            'OpenConnection': {
                'build': {'targets': {'OpenConnection': 'all'}},
                'run': {'config': 'Debug'},
                'archive': {'config': 'Release'},
            },
        },
        'fileGroups': ['Config'],
    }


def write_project_spec(path, spec):
    """Write project.json. Key order matters, so it is not sorted."""
    path.write_text(json.dumps(spec, indent=2) + '\n')


def write_project_spec_and_generate(spec):
    """Write project.json and let XcodeGen turn it into OpenConnection.xcodeproj."""
    write_project_spec(PROJECT_SPEC_PATH, spec)
    subprocess.run(['xcodegen', 'generate', '--spec', str(PROJECT_SPEC_PATH), '--project', str(ROOT)], check=True, cwd=ROOT)


# ---------------------------------------------------------------------------------------------------------------------
# project.pbxproj: native copy phases
# ---------------------------------------------------------------------------------------------------------------------
# System extension bundles are named <bundle identifier>.systemextension: OSSystemExtensionRequest looks them up by that
# name. Native copy phases (instead of a copy script) preserve script sandboxing and let Xcode sign embedded code on
# copy. They are added to the generated text because the spec above does not express them.

def copy_phase_specs(include_endpoint_security, include_geo_seed):
    """One (phase label, product or file name, destination in the app, sign on copy) entry per copy phase, in the
    order the phases run."""
    specs = [('Embed filter', FILTER_BUNDLE_IDENTIFIER + '.systemextension', 'Contents/Library/SystemExtensions', True)]
    if include_endpoint_security:
        specs.append(('Embed endpoint security', ENDPOINT_SECURITY_BUNDLE_IDENTIFIER + '.systemextension', 'Contents/Library/SystemExtensions', True))
    specs.append(('Embed daemon', 'openconnection-daemon', 'Contents/Library/LaunchServices', True))
    specs.append(('Embed daemon registration', LAUNCHD_PLIST_NAME, 'Contents/Library/LaunchDaemons', False))
    specs.append(('Embed command line tool', 'openconnection', 'Contents/Helpers', True))
    # The daemon's main bundle is its own directory, so TrafficStats' resources must also sit next to it.
    specs.append(('Embed daemon suffix list', 'public_suffix_list.dat', 'Contents/Library/LaunchServices', False))
    specs.append(('Embed daemon suffix list source', 'public_suffix_list.source.json', 'Contents/Library/LaunchServices', False))
    if include_geo_seed:
        specs.append(('Embed geolocation seed', 'geoip.ocgeo', 'Contents/Library/LaunchServices', False))
    return specs


def stable_object_identifier(label):
    """A 24-hex-digit pbxproj object identifier derived from the label, so every run produces the same project."""
    return hashlib.sha256(label.encode()).hexdigest()[:24].upper()


def file_reference_identifier(project_text, file_name):
    """Identifier of the PBXFileReference XcodeGen wrote for `file_name`."""
    section = project_text.split('/* Begin PBXFileReference section */', 1)[1]
    section = section.split('/* End PBXFileReference section */', 1)[0]
    match = re.search(r'^\t\t([A-F0-9]{24}) /\* ' + re.escape(file_name) + r' \*/ =', section, re.M)
    if not match:
        raise GenerationError('Missing file reference ' + file_name)
    return match.group(1)


def build_file_entry(build_identifier, file_identifier, file_name, label, sign_on_copy):
    """One PBXBuildFile line that puts a file into a copy phase."""
    attributes = ' settings = {ATTRIBUTES = (CodeSignOnCopy, ); };' if sign_on_copy else ''
    return ('\t\t' + build_identifier + ' /* ' + file_name + ' in ' + label + ' */ = '
            '{isa = PBXBuildFile; fileRef = ' + file_identifier + ';' + attributes + ' };')


def copy_phase_entry(phase_identifier, build_identifier, label, destination):
    """One PBXCopyFilesBuildPhase object. dstSubfolderSpec 1 means "relative to the wrapper" (the .app)."""
    return ('\t\t' + phase_identifier + ' /* ' + label + ' */ = {\n'
            '\t\t\tisa = PBXCopyFilesBuildPhase;\n'
            '\t\t\tbuildActionMask = 2147483647;\n'
            '\t\t\tdstPath = ' + destination + ';\n'
            '\t\t\tdstSubfolderSpec = 1;\n'
            '\t\t\tfiles = (' + build_identifier + ', );\n'
            '\t\t\tname = "' + label + '";\n'
            '\t\t\trunOnlyForDeploymentPostprocessing = 0;\n'
            '\t\t};')


def add_copy_phases(project_text, specs):
    """Return the project text with the copy phases defined and attached to the app target's build phases."""
    build_entries = []
    phase_entries = []
    attached_phases = []
    for label, file_name, destination, sign_on_copy in specs:
        file_identifier = file_reference_identifier(project_text, file_name)
        build_identifier = stable_object_identifier(label + ' build')
        phase_identifier = stable_object_identifier(label + ' phase')
        build_entries.append(build_file_entry(build_identifier, file_identifier, file_name, label, sign_on_copy))
        phase_entries.append(copy_phase_entry(phase_identifier, build_identifier, label, destination))
        attached_phases.append((phase_identifier, label))

    # 1. The build files go at the end of the PBXBuildFile section.
    project_text = project_text.replace(
        '/* End PBXBuildFile section */',
        '\n'.join(build_entries) + '\n/* End PBXBuildFile section */')

    # 2. A new PBXCopyFilesBuildPhase section goes just before the PBXFrameworksBuildPhase section.
    copy_section = '/* Begin PBXCopyFilesBuildPhase section */\n' + '\n'.join(phase_entries) + '\n/* End PBXCopyFilesBuildPhase section */\n\n'
    project_text = project_text.replace(
        '/* Begin PBXFrameworksBuildPhase section */',
        copy_section + '/* Begin PBXFrameworksBuildPhase section */')

    # 3. The phases are appended to the buildPhases list of the OpenConnection native target, which must match once.
    app_target_build_phases = r'(^\t\t[A-F0-9]{24} /\* OpenConnection \*/ = \{\n\t\t\tisa = PBXNativeTarget;.*?buildPhases = \(.*?)(\n\t\t\t\);)'

    def append_phases(match):
        phase_lines = ''
        for phase_identifier, label in attached_phases:
            phase_lines += '\n\t\t\t\t' + phase_identifier + ' /* ' + label + ' */,'
        return match.group(1) + phase_lines + match.group(2)

    project_text, match_count = re.subn(app_target_build_phases, append_phases, project_text, flags=re.M | re.S)
    if match_count != 1:
        raise GenerationError('App target copy phase insertion failed')
    return project_text


def patch_project_file(specs):
    """Rewrite the generated project.pbxproj with the copy phases added."""
    project_text = PROJECT_FILE_PATH.read_text()
    PROJECT_FILE_PATH.write_text(add_copy_phases(project_text, specs))


# ---------------------------------------------------------------------------------------------------------------------
# Workspace
# ---------------------------------------------------------------------------------------------------------------------

def write_workspace():
    """A workspace that holds only the generated project."""
    WORKSPACE_DIRECTORY.mkdir(exist_ok=True)
    contents = '<?xml version="1.0" encoding="UTF-8"?><Workspace version="1.0"><FileRef location="group:OpenConnection.xcodeproj"/></Workspace>\n'
    (WORKSPACE_DIRECTORY / 'contents.xcworkspacedata').write_text(contents)


def main():
    """Validate the options, write Config/, generate and patch the project, write the workspace."""
    parser = build_argument_parser()
    arguments = parser.parse_args()
    validate_arguments(parser, arguments)

    team = arguments.team or ''
    include_endpoint_security = not arguments.no_endpoint_security
    include_geo_seed = GEO_SEED_PATH.is_file()

    if arguments.output_directory:
        arguments.output_directory.mkdir(parents=True, exist_ok=True)
        write_config_files(arguments.output_directory / 'Config', arguments.build_number, arguments.signing)
        write_project_spec(arguments.output_directory / 'project.json', xcodegen_spec(arguments, team, include_endpoint_security, include_geo_seed))
        return 0

    try:
        write_config_files(CONFIG_DIRECTORY, arguments.build_number, arguments.signing)
        write_project_spec_and_generate(xcodegen_spec(arguments, team, include_endpoint_security, include_geo_seed))
        patch_project_file(copy_phase_specs(include_endpoint_security, include_geo_seed))
        write_workspace()
    except GenerationError as error:
        print('generate.py: error: ' + str(error), file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as error:
        print('generate.py: error: ' + ' '.join(error.cmd) + ' exited with status ' + str(error.returncode), file=sys.stderr)
        return 1

    print(SUCCESS_MESSAGE)
    return 0


if __name__ == '__main__':
    sys.exit(main())
