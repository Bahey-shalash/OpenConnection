#!/usr/bin/env python3
"""Inspect built artifacts without running them or activating a system extension."""
import argparse,hashlib,json,pathlib,plistlib,re,subprocess
p=argparse.ArgumentParser();p.add_argument('app',type=pathlib.Path);p.add_argument('--signed-team');a=p.parse_args()
app=a.app.resolve();ext=app/'Contents/Library/SystemExtensions/local.openconnection.filter.systemextension'
def info(bundle):return plistlib.loads((bundle/'Contents/Info.plist').read_bytes())
es=app/'Contents/Library/SystemExtensions/local.openconnection.endpointsecurity.systemextension'
# A build made with --no-endpoint-security (its entitlement needs Apple's approval) has no second extension.
has_es=es.is_dir()
ai,ei=info(app),info(ext);si=info(es) if has_es else None
assert ai['CFBundleIdentifier']=='local.openconnection.app'
assert ei['CFBundleIdentifier']=='local.openconnection.filter'
assert ei['CFBundlePackageType']=='SYSX'
# OSSystemExtensionRequest finds an extension only if its bundle is named <CFBundleIdentifier>.systemextension.
assert ext.name==ei['CFBundleIdentifier']+'.systemextension'
assert ei.get('NSSystemExtensionUsageDescription'),'network extensions must carry NSSystemExtensionUsageDescription'
# NEMachServiceName must start with an App Group the extension's entitlements declare (checked against the signed value when signed).
filter_groups=plistlib.loads((pathlib.Path(__file__).resolve().parent/'Config'/'Filter.entitlements').read_bytes()).get('com.apple.security.application-groups',[])
mach_suffix=ei['NetworkExtension']['NEMachServiceName'].split('.',1)[1]  # drop the team ID prefix
assert any(mach_suffix.startswith(g.replace('$(TeamIdentifierPrefix)','')) for g in filter_groups),'NEMachServiceName is not under an App Group'
assert ei['NetworkExtension']['NEProviderClasses']['com.apple.networkextension.filter-data']=='OpenConnectionXPCFilterDataProvider'
# DNS proxy: exact provider slot and class (vendor evidence: LSDNSProxyProvider in the same slot; our own class name).
assert ei['NetworkExtension']['NEProviderClasses']['com.apple.networkextension.dns-proxy']=='OpenConnectionDNSProxyProvider'
assert set(ei['NetworkExtension']['NEProviderClasses'])=={'com.apple.networkextension.filter-data','com.apple.networkextension.dns-proxy'}
assert ei['OpenConnectionPolicyServiceName']=='local.openconnection.policy.provider'
assert ei['OpenConnectionPolicyBundleIdentifier']=='local.openconnection.daemon'
launch=plistlib.loads((app/'Contents/Library/LaunchDaemons/local.openconnection.policy.plist').read_bytes())
assert launch['BundleProgram']=='Contents/Library/LaunchServices/openconnection-daemon'
assert set(launch['MachServices'])=={'local.openconnection.policy.provider','local.openconnection.policy.agent','local.openconnection.policy.lifecycle'}
# Second system extension: Endpoint Security (process exec/exit events). It is its own bundle with its own identity and has no
# NetworkExtension provider; it talks to the daemon over a separate, separately pinned Mach role.
if has_es:
 assert si['CFBundleIdentifier']=='local.openconnection.endpointsecurity'
 assert si['CFBundlePackageType']=='SYSX'
 assert 'NetworkExtension' not in si,'the Endpoint Security extension must not declare network providers'
 assert si['NSEndpointSecurityEarlyBoot'] is False and si['NSEndpointSecurityRebootRequired'] is False
 assert si['OpenConnectionLifecycleServiceName']=='local.openconnection.policy.lifecycle'
 assert si['OpenConnectionPolicyBundleIdentifier']=='local.openconnection.daemon'
 assert 'OpenConnectionPolicyServiceName' not in si,'the Endpoint Security extension must not know the filter provider role'
binaries={'app':app/'Contents/MacOS'/ai['CFBundleExecutable'],'filter':ext/'Contents/MacOS'/ei['CFBundleExecutable'],'daemon':app/launch['BundleProgram'],'cli':app/'Contents/Helpers/openconnection'}
if has_es:binaries['endpointsecurity']=es/'Contents/MacOS'/si['CFBundleExecutable']
result={'dns_proxy':{'provider_slot':'com.apple.networkextension.dns-proxy','provider_class':'OpenConnectionDNSProxyProvider','vendor_declared_class':'LSDNSProxyProvider (installed Little Snitch metadata)','entitlement':'dns-proxy-systemextension (source file, unsigned build does not apply it)'},'app':str(app),'mode':'developer-signed validation' if a.signed_team else 'unsigned/linker-adhoc layout only','artifacts':{},'limitations':['No executable was launched.','No system extension or launchd service was activated.','Layout and static linkage do not prove provisioning, runtime IPC, enforcement, or OS callbacks.']}
for name,binary in binaries.items():
 assert binary.is_file() and binary.stat().st_mode & 0o111
 kind=subprocess.check_output(['file',str(binary)],text=True).strip();assert 'Mach-O' in kind
 libraries=subprocess.check_output(['otool','-L',str(binary)],text=True)
 # Static module dependencies must not refer to build-directory frameworks at runtime.
 assert not re.search(r'@rpath/(?:PolicyCore|PolicyService|AgentClient|DaemonHost|ConnectionHistory|ProcessIdentityBoundary|AuditTokenSupport|DNSResolver|GeoLookup|OpenConnectionUpdater)\.framework',libraries)
 signature=subprocess.run(['codesign','-d','--verbose=4',str(binary)],capture_output=True,text=True)
 result['artifacts'][name]={'path':str(binary),'bytes':binary.stat().st_size,'sha256':hashlib.sha256(binary.read_bytes()).hexdigest(),'file':kind,'libraries':libraries,'signature':signature.stderr}
 if a.signed_team:
  assert re.fullmatch('[A-Z0-9]{10}',a.signed_team)
  assert 'TeamIdentifier='+a.signed_team in signature.stderr
  assert 'Signature=adhoc' not in signature.stderr and 'flags=0x20002(adhoc' not in signature.stderr
  expected={'app':'local.openconnection.app','filter':'local.openconnection.filter','endpointsecurity':'local.openconnection.endpointsecurity','daemon':'local.openconnection.daemon','cli':'local.openconnection.cli'}[name]
  assert 'Identifier='+expected+'\n' in signature.stderr
  subprocess.run(['codesign','--verify','--strict',str(binary)],check=True)
symbols=subprocess.check_output(['nm','-a',str(binaries['filter'])],text=True)
assert '_OBJC_CLASS_$_OpenConnectionXPCFilterDataProvider' in symbols
# Both providers must be defined (not merely referenced) in the extension executable, and the DNS provider must
# derive from the SDK's NEDNSProxyProvider.
defined=subprocess.check_output(['nm','-U','-g',str(binaries['filter'])],text=True)
assert re.search(r' [SsDd] _OBJC_CLASS_\$_OpenConnectionDNSProxyProvider$',defined,re.M),'DNS proxy provider class is not defined in the extension'
assert re.search(r' [SsDd] _OBJC_CLASS_\$_OpenConnectionXPCFilterDataProvider$',defined,re.M)
assert '_OBJC_CLASS_$_NEDNSProxyProvider' in subprocess.check_output(['nm','-u',str(binaries['filter'])],text=True),'extension does not reference NEDNSProxyProvider'
filter_libraries=result['artifacts']['filter']['libraries']
assert 'NetworkExtension.framework' in filter_libraries and 'Network.framework' in filter_libraries
# Settings schema key shared by host and extension, resolver module symbols linked statically into the extension.
for name in ('filter','app'):
 assert b'OpenConnectionDNSProxySettings' in binaries[name].read_bytes(),name+' lacks the DNS proxy settings key'
assert re.search(r'DNSResolver',subprocess.check_output(['nm','-a',str(binaries['filter'])],text=True)),'resolver package is not linked into the extension'
# DNS exceptions / profile overrides and the DoH bootstrap are linked into the extension; the host carries the settings
# model and the app-settings conversion. Substring checks against mangled names: layout evidence only.
extension_symbols=subprocess.check_output(['nm','-a',str(binaries['filter'])],text=True)
for needed in ('DNSRoutedUpstream','DNSRoutingTable','DNSExceptionRule','DNSActiveProfileWatcher','NWDoHLink','DoHConnectionPool','HTTP2DoHConnection','HPACKDecoder'):
 assert needed in extension_symbols,'extension lacks '+needed
host_symbols=subprocess.check_output(['nm','-a',str(binaries['app'])],text=True)
for needed in ('DNSExceptionRule','DNSRoutingTable','DNSSettingsConversionError','applyDNSActiveProfile'):
 assert needed in host_symbols,'host lacks '+needed
result['dns_exceptions']={'extension_symbols':['DNSRoutedUpstream','DNSRoutingTable','DNSExceptionRule','DNSActiveProfileWatcher'],'doh_bootstrap_symbols':['NWDoHLink','DoHConnectionPool','HTTP2DoHConnection','HPACKDecoder'],'host_symbols':['DNSExceptionRule','DNSRoutingTable','DNSSettingsConversionError','applyDNSActiveProfile']}
# TrafficStats resources (the bundled public suffix list) must sit where the shimmed Bundle.module looks: the app's
# Resources and next to the daemon executable, whose main bundle is its directory.
for folder in (app/'Contents/Resources',app/'Contents/Library/LaunchServices'):
 for resource in ('public_suffix_list.dat','public_suffix_list.source.json'):
  assert (folder/resource).is_file(),str(folder/resource)+' is missing'
# Host: configures NEDNSProxyManager next to NEFilterManager.
host_undefined=subprocess.check_output(['nm','-u',str(binaries['app'])],text=True)
assert '_OBJC_CLASS_$_NEDNSProxyManager' in host_undefined and '_OBJC_CLASS_$_NEFilterManager' in host_undefined
assert '_OBJC_CLASS_$_NEDNSProxyProviderProtocol' in host_undefined
# Source entitlements request the DNS-proxy capability for host and extension. They are not applied in an
# unsigned build; a signed build must be inspected with codesign instead.
here=pathlib.Path(__file__).resolve().parent
for entitlement in ('App.entitlements','Filter.entitlements'):
 values=plistlib.loads((here/'Config'/entitlement).read_bytes())['com.apple.developer.networking.networkextension']
 # Developer ID uses the -systemextension forms; an Apple Development build (build.py --development) uses the plain ones.
 assert ({'dns-proxy-systemextension','content-filter-provider-systemextension'}<=set(values)) or ({'dns-proxy','content-filter-provider'}<=set(values)),entitlement
if has_es:
 # Endpoint Security extension: links EndpointSecurity (and not NetworkExtension), defines its event handling, and references the ES client calls.
 es_libraries=result['artifacts']['endpointsecurity']['libraries']
 assert 'libEndpointSecurity' in es_libraries,'the extension does not link EndpointSecurity'
 assert 'NetworkExtension' not in es_libraries
 es_undefined=subprocess.check_output(['nm','-u',str(binaries['endpointsecurity'])],text=True)
 for symbol in ('_es_new_client','_es_subscribe','_es_delete_client'):
  assert symbol in es_undefined,'missing '+symbol
 es_symbols=subprocess.check_output(['nm','-a',str(binaries['endpointsecurity'])],text=True)
 for needed in ('ESProcessLifecycleSource','ESEventConversion','ProcessLifecycleRelay','XPCLifecycleSender','EndpointSecurityRuntime','ProcessLifecycleEvent'):
  assert needed in es_symbols,'endpoint security extension lacks '+needed
 # Least privilege, both ways: the filter and the host do not link EndpointSecurity, and the extension subscribes to notify events only.
 assert 'EndpointSecurity' not in result['artifacts']['filter']['libraries'] and 'EndpointSecurity' not in result['artifacts']['app']['libraries']
 here=pathlib.Path(__file__).resolve().parent
 es_source=(here.parent/'platform-es'/'EndpointSecurityClient.swift').read_text()
 assert 'ES_EVENT_TYPE_NOTIFY_EXEC' in es_source and 'ES_EVENT_TYPE_NOTIFY_EXIT' in es_source
 assert 'ES_EVENT_TYPE_AUTH_' not in es_source and 'es_respond' not in es_source,'the extension must observe only'
 es_entitlements=plistlib.loads((here/'Config'/'EndpointSecurity.entitlements').read_bytes())
 assert es_entitlements.get('com.apple.developer.endpoint-security.client') is True
 for entitlement in ('App.entitlements','Filter.entitlements'):
  assert 'com.apple.developer.endpoint-security.client' not in plistlib.loads((here/'Config'/entitlement).read_bytes()),entitlement
 result['endpoint_security']={'bundle':str(es),'identifier':si['CFBundleIdentifier'],'lifecycle_mach_service':si['OpenConnectionLifecycleServiceName'],'client_calls':['es_new_client','es_subscribe','es_delete_client'],'subscribed_events':['ES_EVENT_TYPE_NOTIFY_EXEC','ES_EVENT_TYPE_NOTIFY_EXIT'],'entitlement':'com.apple.developer.endpoint-security.client (source file only; cannot run without it)'}
else:
 result['endpoint_security']={'bundle':None,'note':'built with --no-endpoint-security'}

# DNS dashboard and log producer lives in the filter extension; the geolocation database, its monthly updater and the DNS telemetry hub in the daemon.
filter_symbols=subprocess.check_output(['nm','-a',str(binaries['filter'])],text=True)
for name in ('DNSTelemetryCollector','DNSTelemetryReporter','DNSQueryEvent'):
 assert name in filter_symbols,'the filter extension lacks '+name
daemon_symbols=subprocess.check_output(['nm','-a',str(binaries['daemon'])],text=True)
for name in ('GeoDatabaseUpdater','GeoUpdateScheduler','GeoDatabaseProvider','URLSessionGeoDownloader','DNSTelemetryHub','GeoDatabaseStore'):
 assert name in daemon_symbols,'the daemon lacks '+name
assert 'libcompression' in result['artifacts']['daemon']['libraries'],'the daemon must link libcompression (gunzip of the monthly dataset)'
assert b'IP Geolocation by DB-IP' in binaries['daemon'].read_bytes(),'the licence-required attribution text is not in the daemon'
assert b'download.db-ip.com' in binaries['daemon'].read_bytes()
# Attribution text and daemon settings template ship as app resources.
attribution=app/'Contents/Resources/ATTRIBUTION.txt'
assert attribution.is_file() and 'IP Geolocation by DB-IP' in attribution.read_text() and 'CC BY 4.0' in attribution.read_text()
seed=app/'Contents/Library/LaunchServices/geoip.ocgeo'
geo_source=here.parent/'geo'/'Data'/'geoip.ocgeo'
if geo_source.is_file():
 assert seed.is_file() and seed.stat().st_size==geo_source.stat().st_size,'the geolocation seed is missing from the bundle'
 assert seed.read_bytes()[:8]==b'OCGEOIP1'
template_path=app/'Contents/Resources/DaemonSettings.template.json'
template=json.loads(template_path.read_text())
# The daemon settings tie the launchd job, the three pinned roles and the Info.plists together.
assert template['providerBundleIdentifier']==ei['CFBundleIdentifier'] and template['agentBundleIdentifier']==ai['CFBundleIdentifier'] and (not has_es or template['lifecycleBundleIdentifier']==si['CFBundleIdentifier'])
assert {template['providerMachService'],template['agentMachService'],template['lifecycleMachService']}==set(launch['MachServices']),'daemon settings and launchd job disagree on Mach services'
assert template['providerMachService']==ei['OpenConnectionPolicyServiceName'] and (not has_es or template['lifecycleMachService']==si['OpenConnectionLifecycleServiceName'])
assert launch['ProgramArguments'][1:]==['--settings','/Library/Application Support/OpenConnection/settings.json']
assert template['providerTeam']==template['agentTeam']==template['lifecycleTeam']
# The command line tool in Contents/Helpers is the agent listener's second accepted identity.
assert template['cliBundleIdentifier']=='local.openconnection.cli'!=template['agentBundleIdentifier']
if a.signed_team: assert template['providerTeam']==a.signed_team
# The built daemon validates the template itself (parse and validate only: no Keychain access, no listeners, nothing is registered).
import shutil,tempfile
scratch=pathlib.Path(tempfile.mkdtemp(prefix='oc-verify-'))
try:
 settings_copy=scratch/'settings.json';settings_copy.write_text(template_path.read_text());settings_copy.chmod(0o600)
 checked=subprocess.run([str(binaries['daemon']),'--validate-settings',str(settings_copy)],capture_output=True,text=True,timeout=60)
 assert checked.returncode==0 and 'Settings valid' in checked.stdout,'daemon rejected the settings template: '+checked.stderr
finally: shutil.rmtree(scratch,ignore_errors=True)
result['geolocation']={'seed_in_bundle':seed.is_file(),'seed_bytes':seed.stat().st_size if seed.is_file() else None,'attribution':'IP Geolocation by DB-IP','download_host':'download.db-ip.com','daemon_settings_template':str(template_path),'daemon_validated_template':True}
# German localisation: the app's string catalog is compiled into the bundle.
strings=app/'Contents/Resources/de.lproj/Localizable.strings'
assert strings.is_file(),'the compiled German localisation is missing'
try: table=plistlib.loads(strings.read_bytes())
except Exception: table=json.loads(subprocess.check_output(['plutil','-convert','json','-o','-',str(strings)],text=True))
assert len(table)>=600,'German table has only %d entries'%len(table)
result['localization']={'de_entries':len(table),'path':str(strings)}
# Check the tool's embedded identity plist without executing it.
load=subprocess.check_output(['otool','-l',str(binaries['daemon'])],text=True)
assert 'sectname __info_plist' in load
if a.signed_team:
 assert ai['OpenConnectionSigningTeam']==a.signed_team and ei['OpenConnectionPolicyTeamIdentifier']==a.signed_team
 subprocess.run(['codesign','--verify','--deep','--strict',str(app)],check=True)
print(json.dumps(result,indent=2))
