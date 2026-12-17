class HarnessGauge < Formula
  desc "Monitor Claude Code and Codex quotas in the macOS menu bar"
  homepage "https://github.com/faelplg/harness-gauge"
  url "https://github.com/faelplg/harness-gauge.git", tag: "v0.1.1", revision: "902dbbe4e089ad8c18472efe5e88d6962c0ce013"
  license "MIT"
  head "https://github.com/faelplg/harness-gauge.git", branch: "main"

  depends_on "bun"
  depends_on macos: :sequoia

  def install
    require "rubygems/version"

    swift_output = begin
      Utils.safe_popen_read("swift", "--version")
    rescue ErrorDuringExecution
      ""
    end
    swift_version = swift_output[/\bSwift version (\d+\.\d+(?:\.\d+)?)/i, 1]
    if !swift_version || Gem::Version.new(swift_version) < Gem::Version.new("6.2")
      detected = swift_version ? "found Swift #{swift_version}" : "could not detect Swift"
      odie <<~EOS
        Harness Gauge requires Swift 6.2 or newer (#{detected}).
        Install or select Xcode 26 or Command Line Tools 26 or newer.
      EOS
    end

    # Homebrew already sandboxes the build, and SwiftPM cannot nest its sandbox.
    ENV["CLANG_MODULE_CACHE_PATH"] = (buildpath/"swift-module-cache").to_s
    ENV["SWIFTPM_MODULECACHE_OVERRIDE"] = ENV.fetch("CLANG_MODULE_CACHE_PATH")
    system "swift", "build", "-c", "release", "--disable-sandbox", "--package-path", "app"
    bun = formula_opt_bin("bun")/"bun"
    system bun, "scripts/package-homebrew.ts", prefix, opt_prefix, version.to_s,
           "app/.build/release/HarnessGauge", bun
  end

  def caveats
    <<~EOS
      Start the menu bar app and register it at login:
        brew services start harness-gauge

      Before uninstalling, stop and unregister the service:
        brew services stop harness-gauge
    EOS
  end

  # The packaging script supplies the Aqua LaunchAgent in the keg.
  service do
    name macos: "homebrew.mxcl.harness-gauge"
  end

  test do
    require "json"

    contents = opt_prefix/"Harness Gauge.app/Contents"
    bun = opt_prefix/"libexec/bun"
    cli = opt_prefix/"src/cli.ts"
    assert_predicate contents/"MacOS/HarnessGauge", :executable?
    assert_predicate bun, :executable?
    system "/usr/bin/plutil", "-lint", contents/"Info.plist", opt_prefix/"homebrew.mxcl.harness-gauge.plist"

    ENV["HOME"] = testpath.to_s
    ENV["XDG_CACHE_HOME"] = (testpath/"cache").to_s
    ENV["CODEX_HOME"] = (testpath/"codex").to_s
    # The pinned stable source predates the public CLI.
    if head?
      command = bin/"harness-gauge"
      assert_predicate command, :executable?
      # The CLI ships under this one name only, with no alias of any kind.
      assert_equal %w[harness-gauge], bin.children.map { |path| path.basename.to_s }.sort
      assert_match(/^Usage: harness-gauge /, shell_output("#{command.to_s.shellescape} --help"))
      output = shell_output("#{command.to_s.shellescape} --no-alerts")
    else
      output = shell_output("#{bun.to_s.shellescape} #{cli.to_s.shellescape} --no-alerts")
    end
    assert_equal %w[claude codex], JSON.parse(output).map { |report| report.fetch("harness") }
  end
end
