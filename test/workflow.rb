require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class WorkflowTest < Minitest::Test
  WORKFLOW = YAML.load_file(File.expand_path("../.github/workflows/git-pot.yml", __dir__))
  STEPS = WORKFLOW.fetch("jobs").fetch("git-pot").fetch("steps")

  def setup
    @tmp = Dir.mktmpdir("git-pot")
    @env = {
      "PATH" => "#{@tmp}:#{ENV.fetch('PATH')}",
      "RUNNER_TEMP" => @tmp,
      "GITHUB_PATH" => "#{@tmp}/github-path",
      "LOG" => "#{@tmp}/calls"
    }
  end

  def teardown
    FileUtils.remove_entry(@tmp)
  end

  def stub_command(name, script)
    path = File.join(@tmp, name)
    File.write(path, "#!/bin/bash -e\necho \"#{name} $*\" >>\"$LOG\"\n#{script}\n")
    File.chmod(0755, path)
  end

  def run_script(script)
    Open3.capture2e(@env, "bash", "-eo", "pipefail", "-c", script, chdir: @tmp)
  end
end
