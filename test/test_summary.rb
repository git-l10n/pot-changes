require_relative "workflow"

class SummaryDispatchTest < WorkflowTest
  def setup
    super
    checkout_scripts(@tmp)
    @script = "#{@tmp}/#{SCRIPTS.fetch('summary')}"
    @summary = "#{@tmp}/summary"
    @env.update("BRANCH" => "next", "GITHUB_STEP_SUMMARY" => @summary,
                "LOGIN_NAME" => nil, "PUSH_TOKEN" => nil)
    @results = {"checkout" => {"outcome" => "success"},
                "publish" => {"outcome" => "success"},
                "commit" => {"path" => "2020-01-01.diff", "check_status" => "0"}}
  end

  def test_dispatches_to_summary
    output, status = dispatch_summary(@tmp, @results)
    assert status.success?, output
    assert_includes File.read(@summary), "| pot/next | - | Published (POT updated) | Passed | 2020-01-01.diff |"
  end

  def test_failed_checkout_ignores_stale_script
    File.write(@script, "touch ran; exit 42")
    output, status = dispatch_summary(@tmp, "checkout" => {"outcome" => "failure"})
    assert status.success?, output
    refute File.exist?("#{@tmp}/ran")
    assert_includes File.read(@summary), "Checkout did not succeed (failure)"
    assert_includes File.read(@summary), "pot/next (-) — Failed. Report: -."
  end

  def test_missing_script_after_push
    File.unlink(@script)
    output, status = dispatch_summary(@tmp, @results)
    assert_equal 1, status.exitstatus, output
    assert_includes File.read(@summary), "Missing or unreadable .github/scripts/summary.sh"
    assert_includes File.read(@summary), "pot/next (-) — Published. Report: 2020-01-01.diff."
  end

  def test_script_failure_propagates_without_fallback
    File.write(@script, "exit 42")
    output, status = dispatch_summary(@tmp, @results)
    assert_equal 42, status.exitstatus, output
    refute File.exist?(@summary)
  end
end
