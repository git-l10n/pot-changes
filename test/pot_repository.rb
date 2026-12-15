require_relative "workflow"
require_relative "pot_stubs"

class PotRepositoryTest < WorkflowTest
  include PotStubs

  REF = "refs/heads/pot/master"
  TOKEN = "placeholder-secret"

  def git(repo, *args)
    output, status = Open3.capture2e(@env, @env["GIT"], "-C", File.expand_path(repo, @tmp), *args)
    assert status.success?, output
    output.chomp
  end

  def setup
    super
    # Resolve the real Git before adding the stub. command is a shell builtin.
    git_path, status = Open3.capture2("sh", "-c", "command -v git")
    assert status.success?, "git not found in PATH"
    @env.update(WORKFLOW.fetch("jobs").fetch("git-pot").fetch("env"))
    @env.update("PUSH_TOKEN" => nil, "LOGIN_NAME" => nil, "GIT_ASKPASS" => nil,
                "GIT_HTTP_LOW_SPEED_LIMIT" => nil, "GIT_HTTP_LOW_SPEED_TIME" => nil,
                "GIT_AUTHOR_NAME" => nil, "GIT_AUTHOR_EMAIL" => nil,
                "GIT_COMMITTER_NAME" => nil, "GIT_COMMITTER_EMAIL" => nil,
                "GIT" => git_path.chomp, "GIT_CONFIG_GLOBAL" => "/dev/null",
                "GIT_ALLOW_PROTOCOL" => "file", "BRANCH" => "master", "GITHUB_REPOSITORY" => "owner/test",
                "GITHUB_OUTPUT" => "#{@tmp}/output", "GIT_AUTHOR_DATE" => "2020-01-01T00:00:00Z",
                "GIT_COMMITTER_DATE" => "2020-01-01T00:00:00Z")
  end

  def seed_repositories
    %w[source target].each { |repo| git(".", "init", "--bare", "-b", "master", repo) }
    git(".", "init", "-b", "master", "seed")
    git("seed", "config", "user.email", "test@example.org")
    git("seed", "config", "user.name", "Tester")
    @a, @b = %w[A B].map do |value|
      File.write("#{@tmp}/seed/message", "#{value}\n")
      git("seed", "add", "message")
      git("seed", "commit", "-m", value)
      git("seed", "rev-parse", "HEAD")
    end
    git("seed", "push", "../source", "master")
    @env["A"] = @a
  end

  # Keep the workspace's git/ directory separate from the git stub on PATH.
  def new_workspace
    dir = Dir.mktmpdir("job", @tmp)
    git(dir, "init", "-b", "main")
    checkout_scripts(dir)
    dir
  end

  def init_target(dir)
    git(dir, "init", "-b", "pot/master", "pot-changes")
    "#{dir}/pot-changes"
  end

  def run_script(id, dir, code: 0)
    File.write(@env["GITHUB_OUTPUT"], "")
    output, status = run_workflow_step(id, dir: dir)
    assert_equal code, status.exitstatus, output
    step_outputs
  end

  def step_outputs
    File.readlines(@env["GITHUB_OUTPUT"]).map { |line| line.chomp.split("=", 2) }.to_h
  end

  def target_ref
    "refs/heads/pot/#{@env.fetch('BRANCH')}"
  end

  def head
    git("target", "rev-parse", target_ref)
  end

  def check_tree(oid, message)
    assert_equal "#{oid}\trefs/heads/#{@env.fetch('BRANCH')}", git("target", "show", "#{target_ref}:.latest-footprint")
    assert_equal "header\n\n#{message}", git("target", "show", "#{target_ref}:po/git.pot")
  end

  def report
    git("target", "show", "#{target_ref}:2020-01-01.diff")
  end
end
