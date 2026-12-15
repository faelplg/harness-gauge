class HarnessGauge < Formula
  desc "Monitor Claude Code and Codex quotas in the macOS menu bar"
  homepage "https://github.com/faelplg/quota-pill"
  url "https://github.com/faelplg/quota-pill.git", branch: "main"
  version "0.1.1"
  license "MIT"

  depends_on macos: :sequoia
  depends_on "bun"

  def install
    # Homebrew already sandboxes the build, and SwiftPM cannot nest its sandbox.
    ENV["CLANG_MODULE_CACHE_PATH"] = (buildpath/"swift-module-cache").to_s
    ENV["SWIFTPM_MODULECACHE_OVERRIDE"] = ENV.fetch("CLANG_MODULE_CACHE_PATH")
    system "swift", "build", "-c", "release", "--disable-sandbox", "--package-path", "app"
    bun = Formula["bun"].opt_bin/"bun"
    system bun, "scripts/package-homebrew.ts", prefix, opt_prefix, version.to_s,
           "app/.build/release/QuotaPill", bun
  end

  # The packaging script supplies the Aqua LaunchAgent in the keg.
  service do
    name macos: "homebrew.mxcl.harness-gauge"
  end

  def caveats
    <<~EOS
      Start the menu bar app and register it at login:
        brew services start harness-gauge

      Before uninstalling, stop and unregister the service:
        brew services stop harness-gauge
    EOS
  end

  test do
    assert_predicate prefix/"Harness Gauge.app/Contents/MacOS/QuotaPill", :executable?
    bun = Formula["bun"].opt_bin/"bun"
    assert_match "Usage:", shell_output("#{bun.to_s.shellescape} #{(prefix/"src/cli.ts").to_s.shellescape} --invalid-option 2>&1", 2)
  end
end
