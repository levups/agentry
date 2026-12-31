# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "open3"
require "tmpdir"

class BotSyncTest < Minitest::Test
  test "a crawler without tags is synced and counted without inventing a category" do
    Dir.mktmpdir do |directory|
      root = Pathname(directory)
      %w[script tmp/bot_sources corpus docs].each { root.join(_1).mkpath }
      %w[sync_bots.rb bot_coverage.rb].each { FileUtils.cp(Agentry.root.join("script", _1), root.join("script")) }
      FileUtils.ln_s(Agentry.root.join("lib"), root.join("lib"))
      root.join("bots.yml").write("examplebot: ExampleBot\n")
      root.join("corpus/user_agents.txt").write("")
      root.join("tmp/bot_sources/robots.json").write(JSON.generate("ExampleAI" => {function: "AI Assistants"}))
      entries = [
        {pattern: "(ExampleFetch)?", instances: ["ExampleFetch/1"], addition_date: "2026/01/01"},
        {pattern: "ExampleAI", instances: ["ExampleAI/1"]},
        {pattern: "site-monitor(-scan)?\\/", instances: ["site-monitor/1.0", "site-monitor-scan/1.0"], tags: ["monitoring"]},
        {pattern: "ExampleDriver", instances: ["ExampleDriver/1"], tags: ["browser-automation"], addition_date: "2026/01/01"}
      ]
      root.join("tmp/bot_sources/crawler-user-agents.json").write(JSON.generate(entries))

      run_script(root, "script/sync_bots.rb", "--offline")
      assert_equal({"examplebot" => "ExampleBot", "exampleai" => "ExampleAI", "examplefetch" => "ExampleFetch",
                    "site-monitor/" => "site-monitor", "site-monitor-scan/" => "site-monitor-scan"},
        YAML.load_file(root.join("bots.yml")))
      assert_equal({"ai_assistant" => ["exampleai"], "browser_automation" => ["exampledriver"],
                    "monitoring_and_analytics" => ["site-monitor-scan/", "site-monitor/"]},
        YAML.load_file(root.join("bot_categories.yml")))

      run_script(root, "script/bot_coverage.rb", root.join("lib").to_s)
      coverage = JSON.load_file(root.join("docs/bot_coverage.json"))
      assert_equal 6, coverage.dig("total", "user_agents")
      assert_includes coverage["categories"].map { _1["category"] }, "uncategorized"
      assert_equal 1, coverage.dig("recent_crawlers", "user_agents")
    end
  end

  private

  def run_script(root, *arguments)
    output, status = Open3.capture2e(RbConfig.ruby, *arguments, chdir: root)
    assert status.success?, output
  end
end
