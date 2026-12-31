from pathlib import Path
import sys

pbx = Path(sys.argv[1] if len(sys.argv) > 1 else 'apps/mobile/ios/Runner.xcodeproj/project.pbxproj')
s = pbx.read_text()
needle = '\t\t\tbuildSettings = {\n'
if '$(SRCROOT)/../../../wireguard-go-out' in s:
    print('Library search path already present')
    raise SystemExit(0)
addition = '''\t\t\t\tLIBRARY_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"$(SRCROOT)/../../../wireguard-go-out",
\t\t\t\t);
'''
count = s.count(needle)
if count == 0:
    raise SystemExit('No buildSettings blocks found')
s = s.replace(needle, needle + addition)
pbx.write_text(s)
print(f'Added wireguard-go-out library search path to {count} Xcode build configurations')
