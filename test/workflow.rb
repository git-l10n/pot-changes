require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class WorkflowTest < Minitest::Test
  WORKFLOW = YAML.load_file(File.expand_path("../.github/workflows/git-pot.yml", __dir__))
  STEPS = WORKFLOW.fetch("jobs").fetch("git-pot").fetch("steps")
  BY_ID = STEPS.to_h { |step| [step.fetch("id"), step] }
  SCRIPTS = {
    "skip-if-redundant" => ".github/scripts/prepare-pot.sh",
    "prepare-target" => ".github/scripts/prepare-target.sh",
    "install-gettext" => ".github/scripts/install-gettext.sh",
    "generate" => ".github/scripts/generate-pot.sh",
    "install-git-po-helper" => ".github/scripts/install-git-po-helper.sh",
    "commit" => ".github/scripts/commit-pot.sh",
    "publish" => ".github/scripts/publish-pot.sh",
    "summary" => ".github/scripts/summary.sh"
  }

  def setup
    @tmp = Dir.mktmpdir("git-pot")
    @env = {
      "PATH" => "#{@tmp}:#{ENV.fetch('PATH')}",
      "RUNNER_TEMP" => @tmp,
      "GITHUB_PATH" => "#{@tmp}/github-path",
      "GITHUB_ENV" => "#{@tmp}/github-env",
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

  def checkout_scripts(dir)
    FileUtils.mkdir_p("#{dir}/.github")
    FileUtils.cp_r(File.expand_path("../.github/scripts", __dir__), "#{dir}/.github")
  end

  # Simulate the runner applying installer exports to a fresh process.
  def run_after_install(*command)
    env = @env.dup
    File.foreach(env.fetch("GITHUB_PATH")) do |line|
      env["PATH"] = "#{line.chomp}:#{env.fetch('PATH')}"
    end
    exports = env.fetch("GITHUB_ENV")
    if File.exist?(exports)
      File.foreach(exports) do |line|
        key, value = line.chomp.split("=", 2)
        env[key] = value
      end
    end
    Open3.capture2e(env, *command, chdir: @tmp)
  end

  def step_inputs(id, results)
    step = BY_ID.fetch(id)
    inputs = step.fetch("env", {}).reject { |_, value| value.start_with?('${{ vars.', '${{ secrets.') }
    inputs.transform_values! do |value|
      match = value.match(/\A\$\{\{ steps\.([\w-]+)\.(?:outputs\.)?(\w+) \}\}\z/)
      match ? results.dig(*match.captures) || "" : value
    end
  end

  def run_workflow_step(id, dir: @tmp, env: @env, results: {})
    Open3.capture2e(env.merge(step_inputs(id, results)), "bash", SCRIPTS.fetch(id), chdir: dir)
  end

  def dispatch_summary(dir, results)
    env = @env.merge(step_inputs("summary", results))
    Open3.capture2e(env, "bash", "-eo", "pipefail", "-c", BY_ID.fetch("summary").fetch("run"), chdir: dir)
  end
end
