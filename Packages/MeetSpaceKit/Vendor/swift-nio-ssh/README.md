# MeetSpace NIOSSH dependency

The library sources and license come from Wellz26/swift-nio-ssh 0.3.4 at
`b93961a2988607a756cbc21a811f406f27aa9ab6`. The package contains the NIOSSH
library target used by Citadel and MeetSpace. It retains the upstream license.

The local change in `NIOSSHSignature.swift` backports the bounds check and error
propagation from [Apple's SwiftNIO SSH 0.14.1 security fix](https://github.com/apple/swift-nio-ssh/security/advisories/GHSA-998x-vgvp-xwpc).
Citadel uses the custom algorithm API from the Wellz26 fork. SwiftPM resolves the
local library for both Citadel and the installer. Remove the local override
when Citadel supports a compatible dependency that includes the fix.
