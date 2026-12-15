require_relative "workflow"

class GettextTest < WorkflowTest
  TOOLS = %w[xgettext msgcat msgfmt msgmerge]

  def setup
    super
    checkout_scripts(@tmp)
    @env["LD_LIBRARY_PATH"] = "/existing"
    stub_command("git", "exit 99")
    TOOLS.each do |tool|
      stub_command(tool, <<~'BASH')
        case "$0" in
          */usr/bin/*)
            test "$LD_LIBRARY_PATH" = "${0%/bin/*}/lib/test-arch:/existing"
            test "$SCENARIO" != library || test "${0##*/}" != msgmerge ;;
          *)
            test "$LD_LIBRARY_PATH" = /existing
            test "${0##*/}" != msgcat || test "$SCENARIO" = ready ||
              { test -f "$RUNNER_TEMP/installed" && test "$SCENARIO" != broken; } || exit 127 ;;
        esac
      BASH
    end
    stub_command("sudo", 'exec "$@"')
    stub_command("apt-get", <<~'BASH')
      case "$1" in
        download)
          test "$SCENARIO" != offline || exit 100
          test "$SCENARIO" != retry || test -f updated || exit 100
          touch gettext_test.deb ;;
        update) touch updated ;;
        install) touch "$RUNNER_TEMP/installed" ;;
      esac
    BASH
    stub_command("dpkg-deb", <<~'BASH')
      case "$SCENARIO" in extract|broken) exit 2 ;; esac
      test "$1" = -x && test -f "$2" || exit 2
      mkdir -p "$3/usr/bin"
      cp "$RUNNER_TEMP"/{xgettext,msgcat,msgfmt,msgmerge} "$3/usr/bin/"
    BASH
    stub_command("dpkg-architecture", 'test "$1" = -qDEB_HOST_MULTIARCH && echo test-arch')
  end

  def check_install(scenario, actions, code: 0, unpacked: false)
    @env["SCENARIO"] = scenario
    output, status = run_workflow_step("install-gettext")
    calls = File.read(@env["LOG"])
    assert_equal code, status.exitstatus, output + calls
    assert_equal actions, calls.scan(/^apt-get (\w+)/).flatten, calls
    refute_match(/^git /, calls)
    if unpacked
      bin = File.read(@env["GITHUB_PATH"]).chomp
      assert_equal Dir.glob("#{@tmp}/gettext.*/usr/bin"), [bin]
      assert_equal "LD_LIBRARY_PATH=#{File.dirname(bin)}/lib/test-arch:/existing\n", File.read(@env["GITHUB_ENV"])
      output, status = run_after_install("msgcat", "--version")
      assert status.success?, output
    else
      refute File.exist?(@env["GITHUB_PATH"])
      refute File.exist?(@env["GITHUB_ENV"])
    end
    assert_equal TOOLS.map { |tool| "#{tool} --version" }, calls.lines.map(&:chomp).last(4) if code.zero?
  end

  def test_reuse
    check_install("ready", [])
  end

  def test_missing_msgcat
    check_install("missing", %w[download], unpacked: true)
  end

  def test_retry
    check_install("retry", %w[download update download], unpacked: true)
  end

  def test_download_failure
    check_install("offline", %w[download update download install])
  end

  def test_extraction_failure
    check_install("extract", %w[download update install])
  end

  def test_library_failure
    check_install("library", %w[download update install])
  end

  def test_final_probe_failure
    check_install("broken", %w[download update install], code: 1)
  end
end
