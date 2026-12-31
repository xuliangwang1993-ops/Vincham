from pathlib import Path
p=Path('apps/mobile/ios/Runner.xcodeproj/project.pbxproj')
s=p.read_text()
old='\t\t\tisa = XCRemoteSwiftPackageReference;\n\t\t\trepositoryURL = "https://github.com/WireGuard/wireguard-apple.git";\n\t\t\trequirement = {\n\t\t\t\tkind = exactVersion;\n\t\t\t\tversion = 1.0.16-27;\n\t\t\t};'
new='\t\t\tisa = XCLocalSwiftPackageReference;\n\t\t\trelativePath = "../../../wireguard-apple";'
assert old in s
p.write_text(s.replace(old,new))
