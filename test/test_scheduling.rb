require_relative "workflow"

class SchedulingTest < WorkflowTest
  JOB = WORKFLOW.fetch("jobs").fetch("git-pot")

  def test_matrix_job_timeout
    assert_equal 15, JOB.fetch("timeout-minutes")
  end

  def test_triggers_share_one_group_per_target_branch
    # YAML 1.1 parses the unquoted "on" key as true.
    triggers = WORKFLOW["on"] || WORKFLOW.fetch(true)
    assert_equal %w[push schedule workflow_dispatch], triggers.keys.sort
    refute WORKFLOW.key?("concurrency")
    assert_equal %w[master next seen], JOB.dig("strategy", "matrix", "branch")
    assert_equal '${{ github.workflow }}-${{ matrix.branch }}', JOB.dig("concurrency", "group")
    assert_equal false, JOB.dig("concurrency", "cancel-in-progress")
    assert_equal false, JOB.dig("strategy", "fail-fast")
  end
end
