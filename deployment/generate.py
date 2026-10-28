#!/usr/bin/env python3
"""Generate reproducible native targets from original local source; never installs or signs."""
from pathlib import Path
import argparse,json,plistlib,re,subprocess,hashlib
ROOT=Path(__file__).resolve().parent
p=argparse.ArgumentParser();p.add_argument('--team');p.add_argument('--identity');p.add_argument('--app-profile');p.add_argument('--filter-profile');p.add_argument('--endpoint-security-profile')
# development: Apple Development certificate, Xcode-managed profiles (xcodebuild -allowProvisioningUpdates), the development
# NetworkExtension entitlement values; for local testing only. developer-id: the distribution form with manual profiles.
p.add_argument('--signing',choices=['none','development','developer-id'],default='none')
# Leave out the Endpoint Security extension (its entitlement needs Apple's separate approval).
p.add_argument('--no-endpoint-security',action='store_true')
# macOS replaces an installed system extension only when CFBundleVersion increases; build.py passes a timestamp.
p.add_argument('--build-number',default='1');a=p.parse_args()
if not re.fullmatch('[0-9]+(\\.[0-9]+){0,2}',a.build_number):p.error('--build-number must be numeric')
if a.signing=='development' and not a.team:p.error('--signing development requires --team')
with_es=not a.no_endpoint_security
if a.team and not re.fullmatch('[A-Z0-9]{10}',a.team):p.error('--team must be the actual ten-character developer team ID')
team=a.team or ''
def plist(name,value):
 (ROOT/'Config'/name).write_bytes(plistlib.dumps(value,sort_keys=True))
common={'CFBundleDevelopmentRegion':'en','CFBundleVersion':a.build_number,'CFBundleShortVersionString':'0.1.0','LSMinimumSystemVersion':'15.4'}
plist('AppInfo.plist',dict(common,CFBundleIdentifier='$(PRODUCT_BUNDLE_IDENTIFIER)',CFBundleName='OpenConnection',CFBundleExecutable='$(EXECUTABLE_NAME)',CFBundlePackageType='APPL',CFBundleLocalizations=['en','de'],NSHighResolutionCapable=True,NSSystemExtensionUsageDescription='OpenConnection needs its network filter to apply your application connection rules.',NSLocationUsageDescription='The Network Monitor draws connections from where this Mac is. The location stays on this Mac.',NSLocationWhenInUseUsageDescription='The Network Monitor draws connections from where this Mac is. The location stays on this Mac.',OpenConnectionSigningTeam='$(OPENCONNECTION_TEAM_ID)'))
# macOS refuses a network-extension-category system extension whose own Info.plist lacks NSSystemExtensionUsageDescription.
plist('FilterInfo.plist',dict(common,CFBundleIdentifier='$(PRODUCT_BUNDLE_IDENTIFIER)',CFBundleName='OpenConnection Filter',NSSystemExtensionUsageDescription='Applies your OpenConnection rules to network connections and DNS lookups.',CFBundleExecutable='$(EXECUTABLE_NAME)',CFBundlePackageType='SYSX',NetworkExtension={'NEMachServiceName':'$(TeamIdentifierPrefix)local.openconnection.filter','NEProviderClasses':{'com.apple.networkextension.filter-data':'OpenConnectionXPCFilterDataProvider','com.apple.networkextension.dns-proxy':'OpenConnectionDNSProxyProvider'}},OpenConnectionPolicyServiceName='local.openconnection.policy.provider',OpenConnectionPolicyTeamIdentifier='$(OPENCONNECTION_TEAM_ID)',OpenConnectionPolicyBundleIdentifier='local.openconnection.daemon'))
plist('EndpointSecurityInfo.plist',dict(common,CFBundleIdentifier='$(PRODUCT_BUNDLE_IDENTIFIER)',CFBundleName='OpenConnection Endpoint Security',NSSystemExtensionUsageDescription='Tells OpenConnection when programs start and stop, so rules follow the right process.',CFBundleExecutable='$(EXECUTABLE_NAME)',CFBundlePackageType='SYSX',NSEndpointSecurityEarlyBoot=False,NSEndpointSecurityRebootRequired=False,OpenConnectionLifecycleServiceName='local.openconnection.policy.lifecycle',OpenConnectionPolicyTeamIdentifier='$(OPENCONNECTION_TEAM_ID)',OpenConnectionPolicyBundleIdentifier='local.openconnection.daemon'))
plist('DaemonInfo.plist',dict(common,CFBundleIdentifier='local.openconnection.daemon',CFBundleName='OpenConnection policy service',CFBundleExecutable='openconnection-daemon'))
# The command line tool ships inside the app (Contents/Helpers/openconnection) with its own identifier, which the daemon's agent pin also accepts.
plist('CLIInfo.plist',dict(common,CFBundleIdentifier='local.openconnection.cli',CFBundleName='openconnection',CFBundleExecutable='openconnection'))
# Daemon settings template: the values that tie the launchd job, the three pinned roles and the geolocation seed together. The daemon reads its real
# settings from the path in the launchd job's arguments; an installer copies this file there with the actual team ID. verify.py checks it against the plists.
tmpl_team=team or 'XXXXXXXXXX'
(ROOT/'Config'/'DaemonSettings.template.json').write_text(json.dumps({
 '_note':'Template. Replace the team ID with the actual signing team, then install as /Library/Application Support/OpenConnection/settings.json (owner root, mode 0600). The Keychain items it names must be provisioned first; the daemon never creates keys.',
 'providerTeam':tmpl_team,'providerBundleIdentifier':'local.openconnection.filter','providerMachService':'local.openconnection.policy.provider',
 'agentTeam':tmpl_team,'agentBundleIdentifier':'local.openconnection.app','agentMachService':'local.openconnection.policy.agent','cliBundleIdentifier':'local.openconnection.cli',
 'lifecycleTeam':tmpl_team,'lifecycleBundleIdentifier':'local.openconnection.endpointsecurity','lifecycleMachService':'local.openconnection.policy.lifecycle',
 'configurationPath':'/Library/Application Support/OpenConnection/configuration.enc','historyPath':'/Library/Application Support/OpenConnection/history.enc',
 'keychainAccount':'master-v1','keyIdentifier':'configuration-v1','historySaveIntervalSeconds':60,
 'geoPath':'/Library/Application Support/OpenConnection/geo','geoSeedPath':'/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo','geoEnabled':True,'geoUpdatesEnabled':True},indent=2,sort_keys=True)+'\n')
# Apple Development profiles grant the plain NetworkExtension values; Developer ID profiles grant the -systemextension forms.
ne_values=['content-filter-provider','dns-proxy'] if a.signing=='development' else ['content-filter-provider-systemextension','dns-proxy-systemextension']
# NetworkExtension requires the provider's NEMachServiceName to start with one of its App Groups; the team-prefixed group
# $(TeamIdentifierPrefix)local.openconnection covers $(TeamIdentifierPrefix)local.openconnection.filter.
app_groups=['$(TeamIdentifierPrefix)local.openconnection']
plist('App.entitlements',{'com.apple.developer.system-extension.install':True,'com.apple.security.personal-information.location':True,'com.apple.developer.networking.networkextension':ne_values,'com.apple.security.application-groups':app_groups})
plist('Filter.entitlements',{'com.apple.developer.networking.networkextension':ne_values,'com.apple.security.app-sandbox':False,'com.apple.security.application-groups':app_groups})
plist('EndpointSecurity.entitlements',{'com.apple.developer.endpoint-security.client':True,'com.apple.security.app-sandbox':False})
plist('local.openconnection.policy.plist',{'Label':'local.openconnection.policy','BundleProgram':'Contents/Library/LaunchServices/openconnection-daemon','ProgramArguments':['openconnection-daemon','--settings','/Library/Application Support/OpenConnection/settings.json'],'MachServices':{'local.openconnection.policy.provider':True,'local.openconnection.policy.agent':True,'local.openconnection.policy.lifecycle':True},'ProcessType':'Interactive','KeepAlive':{'SuccessfulExit':False}})
packages={name:{'path':str(ROOT.parent/folder)} for name,folder in [('Core','clone'),('Service','service'),('Identity','identity'),('History','monitor'),('Agent','app'),('Daemon','daemon')]}
def package(name,product):return {'package':name,'product':product}
base={'MACOSX_DEPLOYMENT_TARGET':'15.4','SWIFT_VERSION':'6.0','ENABLE_HARDENED_RUNTIME':'YES','ENABLE_DEBUG_DYLIB':'NO','REGISTER_APP_WITH_LAUNCH_SERVICES':'NO','CODE_SIGN_STYLE':'Manual','DEVELOPMENT_TEAM':team,'OPENCONNECTION_TEAM_ID':team,'GENERATE_INFOPLIST_FILE':'NO','CLANG_MODULE_CACHE_PATH':'$(PROJECT_DIR)/build/ModuleCache','SWIFT_MODULE_CACHE_PATH':'$(PROJECT_DIR)/build/ModuleCache'}
copy='''set -eu
extension="$BUILT_PRODUCTS_DIR/OpenConnectionFilter.systemextension"
root="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
mkdir -p "$root/Library/SystemExtensions" "$root/Library/LaunchServices" "$root/Library/LaunchDaemons"
/usr/bin/ditto "$extension" "$root/Library/SystemExtensions/OpenConnectionFilter.systemextension"
/usr/bin/ditto "$BUILT_PRODUCTS_DIR/openconnection-daemon" "$root/Library/LaunchServices/openconnection-daemon"
/usr/bin/ditto "$SRCROOT/Config/local.openconnection.policy.plist" "$root/Library/LaunchDaemons/local.openconnection.policy.plist"
'''
spec={'name':'OpenConnection','options':{'deploymentTarget':{'macOS':'15.4'},'createIntermediateGroups':True},'settings':{'base':base},'packages':packages,'targets':{
 'OpenConnection':{'type':'application','platform':'macOS','sources':[{'path':'../app/Sources/OpenConnectionApp'},{'path':'Sources/DeploymentController.swift'},{'path':'Sources/DeploymentActivator.swift'},{'path':'Sources/DNSSettingsConversion.swift'},{'path':'../platform/DNSProxySettings.swift'},{'path':'../platform/DNSProxyRoutingModel.swift'},{'path':'../monitor/Sources/TrafficStats/Resources/public_suffix_list.dat','buildPhase':'resources'},{'path':'../monitor/Sources/TrafficStats/Resources/public_suffix_list.source.json','buildPhase':'resources'},{'path':'../app/Resources/Localizable.xcstrings','buildPhase':'resources'},{'path':'Config/DaemonSettings.template.json','buildPhase':'resources'},{'path':'../geo/Data/ATTRIBUTION.txt','buildPhase':'resources'},{'path':'../blocklists','type':'folder','buildPhase':'resources'}]+([{'path':'../geo/Data/geoip.ocgeo','buildPhase':'none'}] if (ROOT.parent/'geo/Data/geoip.ocgeo').is_file() else []),'settings':{'base':{'PRODUCT_BUNDLE_IDENTIFIER':'local.openconnection.app','INFOPLIST_FILE':'Config/AppInfo.plist','CODE_SIGN_ENTITLEMENTS':'Config/App.entitlements','ENABLE_USER_SCRIPT_SANDBOXING':'YES'}},'dependencies':[package('Agent','AgentClient'),package('Core','PolicyCore'),package('Service','PolicyService'),package('History','ConnectionHistory'),{'target':'OpenConnectionFilter','embed':False,'link':False},{'target':'OpenConnectionDaemon','embed':False,'link':False}],'postBuildScripts':[{'name':'Embed original filter and policy host','script':copy,'basedOnDependencyAnalysis':False,'inputFiles':['$(BUILT_PRODUCTS_DIR)/OpenConnectionFilter.systemextension','$(BUILT_PRODUCTS_DIR)/openconnection-daemon','$(SRCROOT)/Config/local.openconnection.policy.plist'],'outputFiles':['$(TARGET_BUILD_DIR)/$(CONTENTS_FOLDER_PATH)/Library']}]},
 'OpenConnectionFilter':{'type':'system-extension','platform':'macOS','sources':[{'path':'../platform/FilterDataProvider.swift'},{'path':'../platform/XPCDecisionBridge.swift'},{'path':'../platform/DNSProxySettings.swift'},{'path':'../platform/DNSProxyCore.swift'},{'path':'../platform/DNSProxyFlows.swift'},{'path':'../platform/DNSProxyRoutingModel.swift'},{'path':'../platform/DNSProxyRouting.swift'},{'path':'../platform/DNSProxyTelemetry.swift'},{'path':'../platform/DNSProxyProvider.swift'},{'path':'Sources/FilterMain.swift'}],'settings':{'base':{'PRODUCT_BUNDLE_IDENTIFIER':'local.openconnection.filter','PRODUCT_NAME':'local.openconnection.filter','INFOPLIST_FILE':'Config/FilterInfo.plist','CODE_SIGN_ENTITLEMENTS':'Config/Filter.entitlements','SWIFT_VERSION':'5.0','INSTALL_PATH':'$(CONTENTS_FOLDER_PATH)/Library/SystemExtensions','SKIP_INSTALL':'YES'}},'dependencies':[package('Core','PolicyCore'),package('Service','PolicyService'),package('History','ConnectionHistory')]},
 'OpenConnectionCommandLine':{'type':'tool','platform':'macOS','sources':[{'path':'../cli/Sources/openconnection'}],'settings':{'base':{'PRODUCT_NAME':'openconnection','PRODUCT_BUNDLE_IDENTIFIER':'local.openconnection.cli','INFOPLIST_FILE':'Config/CLIInfo.plist','CREATE_INFOPLIST_SECTION_IN_BINARY':'YES','SKIP_INSTALL':'YES'}},'dependencies':[]},
 'OpenConnectionDaemon':{'type':'tool','platform':'macOS','sources':[{'path':'../daemon/Sources/OpenConnectionDaemon'}],'settings':{'base':{'PRODUCT_NAME':'openconnection-daemon','PRODUCT_BUNDLE_IDENTIFIER':'local.openconnection.daemon','INFOPLIST_FILE':'Config/DaemonInfo.plist','CREATE_INFOPLIST_SECTION_IN_BINARY':'YES','SKIP_INSTALL':'YES'}},'dependencies':[package('Daemon','DaemonHost')]}
},'schemes':{'OpenConnection':{'build':{'targets':{'OpenConnection':'all'}},'run':{'config':'Debug'},'archive':{'config':'Release'}}}}
# Xcode27's local Swift-package resolver failed to bind these local products in this
# environment. Compile the same unchanged package source directories as native static
# framework modules. The original SwiftPM manifests/tests remain canonical and untouched.
modules = {
 'AuditTokenSupport':('../identity/Sources/AuditTokenSupport',[]),
 'PolicyCore':('../clone/Sources/PolicyCore',[]),
 'ProcessIdentityBoundary':('../identity/Sources/ProcessIdentityBoundary',['AuditTokenSupport']),
 'ConnectionHistory':('../monitor/Sources/ConnectionHistory',[]),
 'TrafficStats':('../monitor/Sources/TrafficStats',[]),
 'SubscriptionUpdater':('../subscriptions/Sources/SubscriptionUpdater',['PolicyCore']),
 'PolicyService':('../service/Sources/PolicyService',['PolicyCore','ProcessIdentityBoundary','ConnectionHistory','TrafficStats']),
 'AgentClient':('../app/Sources/AgentClient',['PolicyService','PolicyCore','ProcessIdentityBoundary','ConnectionHistory']),
 'OpenConnectionUpdater':('../updater/Sources/OpenConnectionUpdater',[]),
 'OpenConnectionKit':('../app/Sources/OpenConnectionKit',['AgentClient','PolicyCore','PolicyService','ConnectionHistory','ProcessIdentityBoundary','TrafficStats','OpenConnectionUpdater','GeoLookup']),
 'GeoLookup':('../geo/Sources/GeoLookup',[]),
 'DaemonHost':('../daemon/Sources/DaemonHost',['PolicyCore','PolicyService','ConnectionHistory','SubscriptionUpdater','GeoLookup']),
 'DNSResolver':('../resolver/Sources/DNSResolver',['PolicyCore']),
 'OpenConnectionCLI':('../cli/Sources/OpenConnectionCLI',['AgentClient','PolicyCore','PolicyService','ConnectionHistory'])
}
def native(name): return {'target':name,'embed':False,'link':True}
for name,(path,deps) in modules.items():
    sources = [{'path':path}]
    if name == 'TrafficStats': sources.append({'path':'Sources/TrafficStatsBundleShim.swift'})  # Bundle.module for a SwiftPM-resource target
    if name == 'AuditTokenSupport':
        sources = [{'path':path+'/AuditTokenSupport.c'}, {'path':path+'/include/AuditTokenSupport.h','headerVisibility':'public'}]
    settings = {'PRODUCT_BUNDLE_IDENTIFIER':'local.openconnection.module.'+name,'PRODUCT_MODULE_NAME':name,'MACH_O_TYPE':'staticlib','DEFINES_MODULE':'YES','GENERATE_INFOPLIST_FILE':'YES','SKIP_INSTALL':'YES'}
    target={'type':'framework','platform':'macOS','sources':sources,'settings':{'base':settings},'dependencies':[native(d) for d in deps]}
    if name == 'AuditTokenSupport': target['dependencies'] += [{'sdk':'libbsm.tbd'},{'sdk':'Security.framework'}]
    if name == 'DaemonHost': target['dependencies'] += [{'sdk':'Security.framework'},{'sdk':'LocalAuthentication.framework'}]
    if name == 'GeoLookup': target['dependencies'] += [{'sdk':'libcompression.tbd'}]
    if name in ('DNSResolver','SubscriptionUpdater','OpenConnectionUpdater'): settings['SWIFT_VERSION'] = '5.0'  # these packages build in Swift 5 mode
    spec['targets'][name]=target
spec.pop('packages')
spec['fileGroups']=['Config']
spec['targets']['OpenConnection'].pop('postBuildScripts')
app_modules=[m for m in modules if m!='OpenConnectionCLI']
cli_modules=['OpenConnectionCLI','AgentClient','PolicyCore','PolicyService','ProcessIdentityBoundary','ConnectionHistory','TrafficStats','AuditTokenSupport']
filter_modules=['PolicyCore','PolicyService','ProcessIdentityBoundary','ConnectionHistory','TrafficStats','AuditTokenSupport','DNSResolver']
daemon_modules=['DaemonHost','PolicyCore','PolicyService','ProcessIdentityBoundary','ConnectionHistory','TrafficStats','SubscriptionUpdater','AuditTokenSupport','GeoLookup']
spec['targets']['OpenConnection']['dependencies']=[native(x) for x in app_modules]+[{'target':'OpenConnectionFilter','embed':False,'link':False},{'target':'OpenConnectionDaemon','embed':False,'link':False},{'target':'OpenConnectionCommandLine','embed':False,'link':False}]
spec['targets']['OpenConnectionCommandLine']['dependencies']=[native(x) for x in cli_modules]+[{'sdk':'Security.framework'}]
spec['targets']['OpenConnectionCommandLine']['productName']='openconnection'
spec['targets']['OpenConnectionFilter']['dependencies']=[native(x) for x in filter_modules]
spec['targets']['OpenConnectionDaemon']['dependencies']=[native(x) for x in daemon_modules]
spec['targets']['OpenConnectionDaemon']['productName']='openconnection-daemon'
# XcodeGen names the product reference from productName; the extension bundle must be <bundle id>.systemextension.
spec['targets']['OpenConnectionFilter']['productName']='local.openconnection.filter'
for executable in ['OpenConnection','OpenConnectionDaemon']:
    spec['targets'][executable]['settings']['base']['OTHER_SWIFT_FLAGS']='$(inherited) -parse-as-library'
# The command line tool's main.swift has top-level code; the CLI module is compiled in Swift 6 mode like its package.
# Second system extension: Endpoint Security (process exec/exit events for the policy service). Source from platform-es/ is compiled
# directly, like platform/ for the filter. It links EndpointSecurity and the service modules only; no NetworkExtension.
es_sources=[{'path':'../platform-es/'+name} for name in ['ProcessLifecycleSource.swift','ESEventConversion.swift','EndpointSecurityClient.swift','ProcessLifecycleRelay.swift','XPCLifecycleSender.swift','EndpointSecurityRuntime.swift']]+[{'path':'Sources/EndpointSecurityMain.swift'}]
es_modules=['PolicyCore','PolicyService','ProcessIdentityBoundary','ConnectionHistory','TrafficStats','AuditTokenSupport']
if with_es:
  spec['targets']['OpenConnectionEndpointSecurity']={'type':'system-extension','platform':'macOS','sources':es_sources,'settings':{'base':{'PRODUCT_BUNDLE_IDENTIFIER':'local.openconnection.endpointsecurity','PRODUCT_NAME':'local.openconnection.endpointsecurity','INFOPLIST_FILE':'Config/EndpointSecurityInfo.plist','CODE_SIGN_ENTITLEMENTS':'Config/EndpointSecurity.entitlements','SWIFT_VERSION':'5.0','INSTALL_PATH':'$(CONTENTS_FOLDER_PATH)/Library/SystemExtensions','SKIP_INSTALL':'YES'}},'dependencies':[native(x) for x in es_modules]+[{'sdk':'libEndpointSecurity.tbd'}]}
  spec['targets']['OpenConnection']['dependencies'].append({'target':'OpenConnectionEndpointSecurity','embed':False,'link':False})
  spec['targets']['OpenConnectionEndpointSecurity']['productName']='local.openconnection.endpointsecurity'
for executable in ['OpenConnection','OpenConnectionFilter','OpenConnectionDaemon','OpenConnectionCommandLine']+(['OpenConnectionEndpointSecurity'] if with_es else []):
    spec['targets'][executable]['dependencies'].append({'sdk':'libbsm.tbd'})
if a.signing=='development':
    spec['settings']['base'].update(CODE_SIGN_STYLE='Automatic',CODE_SIGN_IDENTITY='Apple Development')
if a.identity:
    spec['settings']['base']['CODE_SIGN_IDENTITY']=a.identity
if a.app_profile:
    spec['targets']['OpenConnection']['settings']['base']['PROVISIONING_PROFILE_SPECIFIER']=a.app_profile
if a.filter_profile:
    spec['targets']['OpenConnectionFilter']['settings']['base']['PROVISIONING_PROFILE_SPECIFIER']=a.filter_profile
if a.endpoint_security_profile and with_es:
    spec['targets']['OpenConnectionEndpointSecurity']['settings']['base']['PROVISIONING_PROFILE_SPECIFIER']=a.endpoint_security_profile
(ROOT/'project.json').write_text(json.dumps(spec,indent=2)+'\n')
subprocess.run(['xcodegen','generate','--spec',str(ROOT/'project.json'),'--project',str(ROOT)],check=True,cwd=ROOT)
# System extension bundles are named <bundle identifier>.systemextension: OSSystemExtensionRequest looks them up by that name.
# Native copy phases preserve script sandboxing and let Xcode sign embedded code on copy.
project=ROOT/'OpenConnection.xcodeproj/project.pbxproj'
text=project.read_text()
def stable(label):return hashlib.sha256(label.encode()).hexdigest()[:24].upper()
def reference(name):
    section=text.split('/* Begin PBXFileReference section */',1)[1].split('/* End PBXFileReference section */',1)[0]
    result=re.search(r'^\t\t([A-F0-9]{24}) /\* '+re.escape(name)+r' \*/ =',section,re.M)
    if not result:raise ValueError('Missing file reference '+name)
    return result.group(1)
copy_specs=[('Embed filter','local.openconnection.filter.systemextension','Contents/Library/SystemExtensions',True)]+([('Embed endpoint security','local.openconnection.endpointsecurity.systemextension','Contents/Library/SystemExtensions',True)] if with_es else [])+[('Embed daemon','openconnection-daemon','Contents/Library/LaunchServices',True),('Embed daemon registration','local.openconnection.policy.plist','Contents/Library/LaunchDaemons',False),('Embed command line tool','openconnection','Contents/Helpers',True),('Embed daemon suffix list','public_suffix_list.dat','Contents/Library/LaunchServices',False),('Embed daemon suffix list source','public_suffix_list.source.json','Contents/Library/LaunchServices',False)]
if (ROOT.parent/'geo/Data/geoip.ocgeo').is_file():copy_specs.append(('Embed geolocation seed','geoip.ocgeo','Contents/Library/LaunchServices',False))
builds=[];phases=[];phase_ids=[]
for label,name,destination,code in copy_specs:
    file_id=reference(name);build_id=stable(label+' build');phase_id=stable(label+' phase');phase_ids.append((phase_id,label))
    attributes=' settings = {ATTRIBUTES = (CodeSignOnCopy, ); };' if code else ''
    builds.append('\t\t'+build_id+' /* '+name+' in '+label+' */ = {isa = PBXBuildFile; fileRef = '+file_id+';'+attributes+' };')
    phases.append('\t\t'+phase_id+' /* '+label+' */ = {\n\t\t\tisa = PBXCopyFilesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tdstPath = '+destination+';\n\t\t\tdstSubfolderSpec = 1;\n\t\t\tfiles = ('+build_id+', );\n\t\t\tname = "'+label+'";\n\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t};')
text=text.replace('/* End PBXBuildFile section */','\n'.join(builds)+'\n/* End PBXBuildFile section */')
text=text.replace('/* Begin PBXFrameworksBuildPhase section */','/* Begin PBXCopyFilesBuildPhase section */\n'+'\n'.join(phases)+'\n/* End PBXCopyFilesBuildPhase section */\n\n/* Begin PBXFrameworksBuildPhase section */')
pattern=r'(^\t\t[A-F0-9]{24} /\* OpenConnection \*/ = \{\n\t\t\tisa = PBXNativeTarget;.*?buildPhases = \(.*?)(\n\t\t\t\);)'
def attach(match):return match.group(1)+''.join('\n\t\t\t\t'+pid+' /* '+label+' */,' for pid,label in phase_ids)+match.group(2)
text,count=re.subn(pattern,attach,text,flags=re.M|re.S)
if count!=1:raise ValueError('App target copy phase insertion failed')
project.write_text(text)
workspace=ROOT/'OpenConnection.xcworkspace';workspace.mkdir(exist_ok=True)
(workspace/'contents.xcworkspacedata').write_text('<?xml version="1.0" encoding="UTF-8"?><Workspace version="1.0"><FileRef location="group:OpenConnection.xcodeproj"/></Workspace>\n')
print('Generated native source-backed project; no signing, installation, daemon registration or activation performed.')
