require_relative "pot_pipeline"

class PipelineTest < PotPipelineTest
  WORKFLOW.dig("jobs", "git-pot", "strategy", "matrix", "branch").each do |branch|
    define_method("test_publication_cycle_for_#{branch}") do
      @env["BRANCH"] = branch
      source_ref = "refs/heads/#{branch}"
      git("source", "update-ref", source_ref, @a)
      run_job
      check_tree(@a, "A")
      check_summary(@a, "Published (initialized)")
      first = head

      run_job(skip: true)
      check_summary(@a, "Skipped")
      refute_match(/^git clone /, @calls)
      assert_equal first, head

      git("source", "update-ref", source_ref, @b)
      run_job
      check_tree(@b, "B")
      check_summary(@b, "Published (POT updated)", "Passed", "2020-01-01.diff")
      assert_equal first, git("target", "rev-parse", "#{target_ref}^")
    end
  end

  def test_checkout_and_missing_script_fail_before_generation
    {"checkout" => 1, "missing-script" => 127}.each do |fault, code|
      run_job(fault, code: code)
      check_summary("-", "Failed") unless fault == "checkout"
      assert_empty @calls
    end
  end

  def test_concurrent_push_and_rerun
    run_job
    base = head
    git(".", "clone", "-b", "pot/master", "target", "writer")
    git("writer", "-c", "user.name=Writer", "-c", "user.email=writer@example.org",
        "commit", "--allow-empty", "-m", "Concurrent update")
    other = git("writer", "rev-parse", "HEAD")
    git("source", "update-ref", "refs/heads/master", @a)
    run_job("concurrent", code: 1)
    assert_equal 1, @calls.scan(/^git push /).length
    assert_equal other, head
    assert_equal base, git("target", "rev-parse", "#{REF}^")
    assert_empty git("target", "diff", "--name-only", base, REF)
    check_tree(@b, "B")
    run_job
    assert_equal other, git("target", "rev-parse", "#{REF}^")
    assert_equal 1, report.scan(/^#################### /).length
    check_tree(@a, "A")
    updated = head
    run_job(skip: true)
    assert_equal updated, head
  end

  def test_rollback_and_repeat
    run_job(source: @a)
    git("source", "update-ref", "refs/heads/master", @b)
    run_job
    assert_equal ["git ls-remote", "git ls-remote", "curl", "git clone", "git clone"],
                 @calls.scan(/^(?:git ls-remote|curl|git clone|sleep)/)
    check_tree(@b, "B")
    before = head
    old_report = report
    assert_includes @calls, "git-po-helper check-po po/git.pot"
    refute_includes old_report, "git-po-helper check-po"
    refute_includes old_report, "结果不确定"
    refute_includes @log, "::warning::"
    git("source", "update-ref", "refs/heads/master", @a)
    run_job
    assert_equal ["https://raw.githubusercontent.com/owner/test/#{before}/.latest-footprint"],
                 @calls.scan(/^curl .* (https:\/\/.*)$/).flatten
    check_tree(@a, "A")
    assert report.start_with?(old_report)
    assert_includes report, "-B\n+A"
    after = head
    rollback = report
    run_job(skip: true)
    check_summary(@a, "Skipped")
    assert_equal ["git ls-remote", "git ls-remote", "curl", "git ls-remote"],
                 @calls.scan(/^(?:git ls-remote|curl|git clone|sleep)/)
    assert_equal after, head
    assert_equal rollback, report
  end
end
