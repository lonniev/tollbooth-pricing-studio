- Pricing Studio builds for the Mac as a Mac Catalyst app (macOS 26.5 or
  later). The TestFlight workflow gains a mac leg that archives the Catalyst
  build, signs it with the "PricingStudio Mac AppStore" profile and a Mac
  Installer Distribution certificate, and uploads the .pkg to the same App
  Store Connect app. It runs only when the MAC_INSTALLER_CERT_P12_BASE64
  secret exists; otherwise the plan job leaves it out with a notice, and the
  iOS and Watch build is unchanged. The Watch app embeds in the iOS app only,
  the app is sandboxed with outgoing network access on the Mac, and CI also
  builds Catalyst unsigned so a Mac regression shows on the PR.
