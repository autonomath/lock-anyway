import IdleLockCore

// The app starts on the main thread; this tells Swift so, and stops at once if that is ever not true.
MainActor.assumeIsolated {
    IdleLockApplication.main()
}
