require_relative "workflow"

class WorkflowStructureTest < WorkflowTest
  def test_display_names_and_step_order
    assert_equal 'Update pot/${{ matrix.branch }}', WORKFLOW.dig("jobs", "git-pot", "name")
    names = {
      "checkout" => "Check out workflow scripts",
      "skip-if-redundant" => "Check upstream commit and prepare repositories",
      "prepare-target" => "Initialize target branch",
      "install-gettext" => "Install gettext",
      "generate" => "Generate po/git.pot",
      "install-git-po-helper" => "Install git-po-helper",
      "commit" => "Check POT changes and commit report",
      "publish" => 'Push changes to pot/${{ matrix.branch }}',
      "summary" => "Summarize publication results"
    }
    assert_equal names.keys, STEPS.map { |step| step.fetch("id") }
    assert_equal names, BY_ID.transform_values { |step| step.fetch("name") }
  end

  def test_steps
    assert_equal "bash", WORKFLOW.dig("defaults", "run", "shell")
    refute_match(/setup-go|go install/, STEPS.to_s)
    BY_ID.each do |id, step|
      refute step["continue-on-error"]
      condition = case id
                  when "checkout", "skip-if-redundant" then nil
                  when "publish" then "steps.commit.outputs.ready == 'true'"
                  when "summary" then "always()"
                  else "steps.skip-if-redundant.outputs.status != 'skip'"
                  end
      condition ? assert_equal(condition, step["if"], id) : refute(step.key?("if"), id)
      next if id == "checkout"
      refute step.key?("uses")
      refute_includes step.fetch("run"), '${{'
    end
    SCRIPTS.each do |id, path|
      entry = BY_ID.fetch(id).fetch("run")
      if id == "summary"
        assert_includes entry, path
      else
        assert_equal "bash #{path}", entry
      end
      assert File.file?(File.expand_path("../#{path}", __dir__))
    end
  end

  def test_read_only_checkout
    assert_equal({"contents" => "read"}, WORKFLOW.fetch("permissions"))
    refute WORKFLOW.dig("jobs", "git-pot").key?("permissions")
    checkout = BY_ID.fetch("checkout")
    refute checkout.key?("run")
    assert_equal "actions/checkout@v6", checkout.fetch("uses")
    assert_equal({"ref" => '${{ github.sha }}', "fetch-depth" => 1, "persist-credentials" => false,
                  "sparse-checkout" => "/.github/scripts/", "sparse-checkout-cone-mode" => false},
                 checkout.fetch("with"))
  end

  def test_environment
    job = WORKFLOW.fetch("jobs").fetch("git-pot")
    assert_equal '${{ matrix.branch }}', job.dig("env", "BRANCH")
    assert_equal({"GIT_PO_HELPER_VERSION" => '${{ vars.GIT_PO_HELPER_VERSION }}'},
                 BY_ID.fetch("install-git-po-helper").fetch("env"))
    push = BY_ID.fetch("publish")
    assert_equal({"PUSH_TOKEN" => '${{ secrets.PUSH_TOKEN }}', "LOGIN_NAME" => "togtig",
                  "report_msg" => '${{ steps.commit.outputs.report }}'}, push.fetch("env"))
    assert_equal 1, WORKFLOW.to_s.scan(/secrets\./).length
    refute_match(/GITHUB_ENV|secrets\./, File.read(File.expand_path("../#{SCRIPTS.fetch('publish')}", __dir__)))
    refute_match(/PUSH_TOKEN|LOGIN_NAME|github\.token/, [WORKFLOW["env"], job["env"], STEPS - [push]].to_s)
    assert_equal({
      "CHECKOUT_RESULT" => '${{ steps.checkout.outcome }}',
      "SOURCE_OID" => '${{ steps.skip-if-redundant.outputs.oid }}',
      "STATUS" => '${{ steps.skip-if-redundant.outputs.status }}',
      "INITIALIZED" => '${{ steps.generate.outputs.initialized }}',
      "CHECK_RC" => '${{ steps.commit.outputs.check_status }}',
      "UNCERTAIN" => '${{ steps.commit.outputs.uncertain }}',
      "REPORT_PATH" => '${{ steps.commit.outputs.path }}',
      "ARCHIVED" => '${{ steps.commit.outputs.archived }}',
      "PUSH_RESULT" => '${{ steps.publish.outcome }}'
    }, BY_ID.fetch("summary").fetch("env"))
  end
end
