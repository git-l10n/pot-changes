require_relative "workflow"

class HelperReleaseTest < WorkflowTest
  INSTALL = STEPS.find { |step| step["name"] == "Install git-po-helper" }
  RELEASES = "https://github.com/git-l10n/git-po-helper/releases"

  def setup
    super
    @env.update("GIT_PO_HELPER_VERSION" => "", "ARCH" => "amd64", "FAILURE" => "")
    stub_command("dpkg", 'test "$1" = --print-architecture && echo "$ARCH"')
    stub_command("git", "exit 99")
    stub_command("curl", <<~'BASH')
      case "$*" in
        *"/latest") echo "https://github.com/git-l10n/git-po-helper/releases/tag/v2.3.4"; exit ;;
      esac
      asset="git-po-helper-linux-$ARCH"
      test "$FAILURE" != missing || exit 22
      cat >"$asset" <<'HELPER'
      #!/bin/bash
      echo "helper $*" >>"$LOG"
      test "$FAILURE" != startup || exit 7
      echo "$VERSION"
      HELPER
      cp "$asset" other
      sha256sum "$asset" >"$asset.sha256"
      case "$FAILURE" in
        corrupt) echo broken >>"$asset" ;;
        unrelated) sha256sum other >"$asset.sha256" ;;
      esac
    BASH
    # macOS ships a sha256sum without --strict.
    stub_command("sha256sum", 'exec shasum -a 256 "$@"') if RUBY_PLATFORM.include?("darwin")
  end

  def test_configuration
    assert_equal "${{ vars.GIT_PO_HELPER_VERSION }}", INSTALL.fetch("env").fetch("GIT_PO_HELPER_VERSION")
    assert_equal "steps.skip-if-redundant.outputs.status != 'skip'", INSTALL.fetch("if")
    assert STEPS.take_while { |s| s != INSTALL }.any? { |s| s["run"].to_s.include?("gettext") }
    refute_match(/setup-go|go install/, STEPS.to_s)
  end

  def test_push_requires_successful_install
    refute INSTALL["continue-on-error"]
    pushes = STEPS.select { |step| step["run"].to_s.match?(/\bgit\s+push\b/) }
    refute_empty pushes
    pushes.each do |step|
      assert_operator STEPS.index(step), :>, STEPS.index(INSTALL)
      # Actions adds success() implicitly unless a status function is used.
      refute_match(/\b(?:always|failure|cancelled|success)\s*\(/i, step["if"].to_s)
    end
  end

  def test_latest_and_pinned
    [["", "amd64", "v2.3.4"], ["v1.0.0", "arm64", "v1.0.0"]].each do |tag, arch, version|
      @env.update("GIT_PO_HELPER_VERSION" => tag, "ARCH" => arch, "VERSION" => version)
      File.write(@env["LOG"], "")
      output, status = run_script(INSTALL.fetch("run"))
      assert_equal 0, status.exitstatus, output
      assert_equal version, output.lines.last.chomp
      calls = File.read(@env["LOG"])
      assert_equal tag.empty?, calls.include?("#{RELEASES}/latest")
      asset = "#{RELEASES}/download/#{version}/git-po-helper-linux-#{arch}"
      assert_includes calls, "--remote-name #{asset} --remote-name #{asset}.sha256"
      assert_equal "helper version", calls.lines.last.chomp
      dir = File.readlines(@env["GITHUB_PATH"]).last.chomp
      assert File.executable?("#{dir}/git-po-helper")
    end
  end

  def test_invalid_tags
    %w[main v1.2 v1.2.3-rc1 v1.2.3/extra].each do |tag|
      @env["GIT_PO_HELPER_VERSION"] = tag
      _, status = run_script(INSTALL.fetch("run"))
      assert_equal 1, status.exitstatus
      refute File.exist?(@env["LOG"])
      refute File.exist?(@env["GITHUB_PATH"])
    end
  end

  def test_download_verification_and_startup_failures
    {"missing" => 22, "corrupt" => 1, "unrelated" => 1, "startup" => 7}.each do |failure, code|
      @env["FAILURE"] = failure
      File.write(@env["LOG"], "")
      output, status = run_script(INSTALL.fetch("run"))
      assert_equal code, status.exitstatus, output
      calls = File.read(@env["LOG"])
      assert_equal failure == "startup", calls.include?("helper version")
      refute_match(/^git /, calls)
      refute File.exist?(@env["GITHUB_PATH"])
    end
  end
end
