require_relative "pot_repository"

# Run the job against local repositories. Installers have their own suites.
class PotPipelineTest < PotRepositoryTest
  def setup
    super
    seed_repositories
    stub_command("sleep", ":")
    stub_git
    stub_download
    stub_build
    stub_report_tools
  end

  def run_job(fault = "", code: 0, skip: false, source: nil, target: nil)
    @env.update("FAULT" => fault, "MOVE_SOURCE" => source, "MOVE_TARGET" => target)
    File.write(@env["LOG"], "")
    File.write(@env["GITHUB_OUTPUT"], "")
    dir = fault == "checkout" ? Dir.mktmpdir("job", @tmp) : new_workspace
    @env["GITHUB_STEP_SUMMARY"] = "#{dir}/summary"
    results = {}
    @outputs = {}
    failure = nil
    @log = +""
    BY_ID.each_key do |id|
      env = @env
      case id
      when "checkout"
        results[id] = {"outcome" => fault == "checkout" ? "failure" : "success"}
        if fault == "checkout"
          failure = 1
        else
          yield dir if block_given?
          File.unlink("#{dir}/#{SCRIPTS.fetch('skip-if-redundant')}") if fault == "missing-script"
        end
        next
      when "summary"
        # always() runs even after failure.
      when "publish"
        next if failure || results.dig("commit", "ready") != "true"
        if fault == "interrupt"
          failure = 97
          next
        end
        env = @env.merge("PUSH_TOKEN" => TOKEN)
      else
        next if failure || results.dig("skip-if-redundant", "status") == "skip"
        next if %w[install-gettext install-git-po-helper].include?(id)
      end
      File.write(@env["GITHUB_OUTPUT"], "")
      output, status = execute_step(id, dir, env, results)
      @log << output
      @calls = File.read(@env["LOG"])
      fields = step_outputs
      check_preparation(dir, fields, status, fault) if id == "skip-if-redundant"
      @outputs[id] = fields.dup
      fields["outcome"] = status.success? ? "success" : "failure"
      results[id] = fields
      refute_includes output + @calls + File.read(@env["GITHUB_OUTPUT"]), TOKEN
      assert_empty Dir["#{@tmp}/askpass.*"]
      Dir["#{dir}/*/.git/config"].each { |path| refute_includes File.read(path), TOKEN }
      unless status.success?
        refute failure, output
        failure = status.exitstatus
      end
    end
    assert_equal code, failure || 0, @log + @calls
    check_job_result(results, failure, fault, skip)
  end

  def execute_step(id, dir, env, results)
    case id
    when "skip-if-redundant"
      stdout, @prepare_log, status = Open3.capture3(env.merge(step_inputs(id, results)), "bash",
                                                   SCRIPTS.fetch(id), chdir: dir)
      assert_empty stdout
      refute_includes @prepare_log, "partial body"
      exports = @env.fetch("GITHUB_ENV")
      refute_match(/GIT_HTTP_LOW_SPEED_/, File.read(exports)) if File.exist?(exports)
      [@prepare_log, status]
    when "summary"
      dispatch_summary(dir, results)
    else
      run_workflow_step(id, dir: dir, env: env, results: results)
    end
  end

  def check_preparation(dir, fields, status, fault)
    assert_empty Dir["#{dir}/.prepare-pot.*"]
    assert File.directory?("#{dir}/.git")
    assert_equal fault != "missing-script", File.file?("#{dir}/.github/scripts/prepare-pot.sh")
    assert_empty fields unless status.success?
    assert_equal 2, File.readlines(@env["GITHUB_OUTPUT"]).length if status.success?
  end

  def check_job_result(results, failure, fault, skip)
    @summary = File.readlines(@env["GITHUB_STEP_SUMMARY"]).last.chomp
    refute_includes @summary, TOKEN
    if fault == "checkout"
      assert_includes @summary, "pot/#{@env.fetch('BRANCH')} (-) — Failed"
      return
    end
    if failure
      assert_includes @summary, "| Failed |"
      refute_includes @summary, "Published"
      refute results.dig("commit", "ready") unless results.key?("publish") || fault == "interrupt"
      return
    end
    assert_equal skip ? "skip" : "no", results.dig("skip-if-redundant", "status")
    if skip
      refute_match(/^(make |git (commit|push) )/, @calls)
    else
      assert_equal 1, @calls.scan(/^git push /).length
    end
  end

  def check_summary(oid, publication, check = "Not checked", path = "-")
    assert_equal "| pot/#{@env.fetch('BRANCH')} | #{oid} | #{publication} | #{check} | #{path} |", @summary
  end
end
