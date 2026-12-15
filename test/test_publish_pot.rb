require_relative "pot_pipeline"

class PublishPotTest < PotPipelineTest
  def test_missing_token_stops_before_push
    dir = new_workspace
    git(dir, "clone", "#{@tmp}/source", "pot-changes")
    assert_empty run_script("publish", dir, code: 1)
    refute File.exist?(@env["LOG"])
    assert_empty Dir["#{@tmp}/askpass.*"]
  end

  {"interrupt" => 97, "reject" => 1, "lost" => 128}.each do |fault, code|
    define_method("test_retry_after_#{fault}") do
      run_job
      before = head
      git("source", "update-ref", "refs/heads/master", @a)
      run_job(fault, code: code)
      check_summary(@a, "Failed", "Passed")
      assert_equal fault == "interrupt" ? 0 : 1, @calls.scan(/^git push /).length
      assert_equal before, head unless fault == "lost"
      run_job(skip: fault == "lost")
      assert_equal before, git("target", "rev-parse", "#{REF}^")
      assert_equal 1, report.scan(/^#################### /).length
      check_tree(@a, "A")
    end
  end
end
