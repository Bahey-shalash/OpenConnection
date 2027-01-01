#!/usr/bin/env python3
"""Build and inspect the product. Never installs, registers a daemon or activates filters."""
from pathlib import Path
import argparse,datetime,json,subprocess,sys
root=Path(__file__).resolve().parent
sys.path.insert(0,str(root))
from generate import build_number_from
p=argparse.ArgumentParser();mode=p.add_mutually_exclusive_group(required=True);mode.add_argument('--unsigned',action='store_true');mode.add_argument('--signed',action='store_true');mode.add_argument('--development',action='store_true')
p.add_argument('--team');p.add_argument('--identity');p.add_argument('--app-profile');p.add_argument('--filter-profile');p.add_argument('--endpoint-security-profile');p.add_argument('--configuration',choices=['Debug','Release'],default='Debug');p.add_argument('--no-endpoint-security',action='store_true')
# Signing fails on iCloud-synced folders (extended attributes on build products); put derived data outside them.
p.add_argument('--derived-data',type=Path);a=p.parse_args()
derived=(a.derived_data or root/'build').resolve()
if a.development and not a.team:p.error('--development requires --team (Xcode must be signed in to that team)')
if a.development and any([a.identity,a.app_profile,a.filter_profile,a.endpoint_security_profile]):p.error('--development uses Xcode-managed signing; do not pass identities or profiles')
if a.signed and not all([a.team,a.identity,a.app_profile,a.filter_profile]):p.error('--signed requires actual --team --identity --app-profile --filter-profile')
if a.unsigned and any([a.team,a.identity,a.app_profile,a.filter_profile]):p.error('unsigned builds do not accept signing metadata')
if a.signed and not a.identity.startswith('Developer ID Application:'):p.error('this signing path requires an actual Developer ID Application identity')
now=datetime.datetime.now().astimezone();stamp=now.strftime('%Y%m%dT%H%M%S')
# One integer that increases every minute (see generate.py): macOS replaces an installed extension only for a higher CFBundleVersion.
build_number=build_number_from(now)
# Git ignores the log folder, so a fresh clone does not have it.
(root/'Verification').mkdir(parents=True,exist_ok=True)
log=root/'Verification'/('build-'+stamp+'.log');verify=root/'Verification'/('layout-'+stamp+'.json')
commands=[[sys.executable,str(root/'generate.py'),'--build-number',build_number]+(['--signing','development'] if a.development else ['--signing','developer-id'] if a.signed else [])+(['--no-endpoint-security'] if a.no_endpoint_security else [])]
for option in ['team','identity','app_profile','filter_profile','endpoint_security_profile']:
 if getattr(a,option):commands[0]+=['--'+option.replace('_','-'),getattr(a,option)]
commands.append(['xcodebuild','-project',str(root/'OpenConnection.xcodeproj'),'-scheme','OpenConnection','-configuration',a.configuration,'-destination','platform=macOS,arch=arm64','-derivedDataPath',str(derived),'CODE_SIGNING_ALLOWED='+('YES' if a.signed or a.development else 'NO')]+(['-allowProvisioningUpdates'] if a.development else [])+['build'])
record={'started':stamp,'build_number':build_number,'commands':commands,'build_log':str(log),'signed':a.signed,'development':a.development,'status':'running'}
# The folder is not in the repository.
log.parent.mkdir(exist_ok=True)
recordfile=root/'Verification'/('build-'+stamp+'.json');recordfile.write_text(json.dumps(record,indent=2))
# An executable no source change touched is not linked again, but its .dSYM is made again, from the file the last build already stripped: an
# empty one, useless for a crash report. Removing the executables makes every build link them, so each .dSYM is made before the strip.
products=derived/'Build/Products'/a.configuration
for debug_file in products.glob('*.dSYM/Contents/Resources/DWARF/*'):
 bundle=products/debug_file.parents[3].name.removesuffix('.dSYM')
 (bundle/'Contents/MacOS'/debug_file.name if bundle.is_dir() else bundle).unlink(missing_ok=True)
try:
 with log.open('w') as output:
  for command in commands:subprocess.run(command,cwd=root,stdout=output,stderr=subprocess.STDOUT,check=True)
 app=derived/'Build/Products'/a.configuration/'OpenConnection.app'
 command=[sys.executable,str(root/'verify.py'),str(app)]
 if a.signed or a.development:command+=['--signed-team',a.team]
 with verify.open('w') as output:subprocess.run(command,cwd=root,stdout=output,check=True)
 record.update(status='complete',verification=str(verify),app=str(app))
except subprocess.CalledProcessError as error:
 record.update(status='failed',exit_code=error.returncode);raise
except BaseException as error:  # a missing tool, a full disk, Ctrl-C: the record must not say "running" for ever
 record.update(status='failed',error=repr(error));raise
finally:
 recordfile.write_text(json.dumps(record,indent=2))
 with (root/'Verification'/'builds.md').open('a') as out:out.write('\n- '+stamp+' · '+record['status']+' · ['+log.name+'](Verification/'+log.name+') · ['+recordfile.name+'](Verification/'+recordfile.name+')\n')
print(json.dumps(record,indent=2))
