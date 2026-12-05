# Copyright (c) 2026 SUSE LLC.
# SPDX-License-Identifier: MIT

require 'open3'
require 'shellwords'

# Supportconfig of the RKE2 workloads with the kubectl plugin (SUSE/spacewalk#32104).
# /usr is read-only on SL Micro: the plugin goes to a directory of root's home, put on the PATH of each command.
SUPPORTCONFIG_DIR = '/root/mlm-supportconfig'.freeze
SUPPORTCONFIG_PLUGIN = "#{SUPPORTCONFIG_DIR}/kubectl-mlm_supportconfig".freeze
SUPPORTCONFIG_WORK_DIR = "#{SUPPORTCONFIG_DIR}/bundles".freeze
# The plugin stages its work in mktemp -d and /tmp may be read-only on RKE2: it gets a directory of its own.
SUPPORTCONFIG_TMP_DIR = "#{SUPPORTCONFIG_DIR}/tmp".freeze
# The variables that name the namespace of the workloads on each RKE2 host, as rke2_steps.rb uses them.
SUPPORTCONFIG_NAMESPACE_VARIABLE = { 'server' => 'SERVER_NAMESPACE', 'proxy' => 'PROXY_NAMESPACE' }.freeze
# A part of the bundle that is missing. The node collector is left out by the caller: its image may not be pullable in CI.
SUPPORTCONFIG_MISSING_PART = /\A(FAILED|TIMEOUT|PARTIAL|ERROR|SKIPPED \(launch failed)/

# Returns the namespace of the workloads of a host, as the environment of the host names it.
#
# @param host [String] The RKE2 host, 'server' or 'proxy'.
# @return [String] The namespace.
def supportconfig_namespace(host)
  variable = SUPPORTCONFIG_NAMESPACE_VARIABLE.fetch(host) { raise ScriptError, "No namespace variable is known for #{host}" }
  namespace, code = get_target(host).run_local("printenv #{variable}", check_errors: false)
  raise ScriptError, "The environment variable #{variable} is not set on #{host}" unless code.zero? && !namespace.strip.empty?

  namespace.strip
end

# Returns the plugin's script in the checkout of the controller, whose sparse checkout gets the directory when it lacks it.
# WORKAROUND: sumaform's spacewalk_git_repository state (salt/controller/init.sls) sets only 'testsuite' in the sparse checkout of the controller.
# Remove the git call once that state also sets containers/mlm-supportconfig (SUSE/spacewalk#32104).
#
# @return [String] The path of the script on the controller.
def supportconfig_plugin_source
  repository = File.expand_path('../../..', __dir__)
  source = File.join(repository, 'containers', 'mlm-supportconfig', 'kubectl-mlm_supportconfig')
  return source if File.file?(source)

  output, status = Open3.capture2e('git', '-C', repository, 'sparse-checkout', 'add', 'containers/mlm-supportconfig')
  raise ScriptError, "Could not add containers/mlm-supportconfig to the sparse checkout of the controller: #{output}" unless status.success?
  raise ScriptError, "Local file #{source} does not exist on the controller" unless File.file?(source)

  source
end

# Puts the plugin on the host, where kubectl runs, and checks that kubectl finds it.
#
# @param host [String] The RKE2 host, 'server' or 'proxy'.
def install_supportconfig_plugin(host)
  node = get_target(host)
  source = supportconfig_plugin_source
  node.run_local("mkdir -p #{SUPPORTCONFIG_DIR}")
  # scp goes to the same target and port as run_local and hides its failures: the file is checked after it.
  node.scp_upload(source, SUPPORTCONFIG_PLUGIN, host: node.target)
  _out, code = node.run_local("test -f #{SUPPORTCONFIG_PLUGIN}", check_errors: false)
  raise ScriptError, "Remote file #{SUPPORTCONFIG_PLUGIN} does not exist on #{host}" unless code.zero?

  node.run_local("chmod 0755 #{SUPPORTCONFIG_PLUGIN}")
  listing, code = node.run_local("PATH=#{SUPPORTCONFIG_DIR}:$PATH kubectl plugin list", check_errors: false)
  raise ScriptError, "kubectl does not find the plugin on #{host}: #{listing}" unless code.zero? && listing.include?('kubectl-mlm_supportconfig')
end

# Returns the node of a host and the path of the bundle its supportconfig generated.
#
# @param host [String] The RKE2 host, 'server' or 'proxy'.
# @return [Array(RemoteNode, String)] The node and the path of the bundle.
def supportconfig_bundle(host)
  node = get_target(host)
  namespace = Shellwords.escape(supportconfig_namespace(host))
  out, code = node.run_local("ls #{SUPPORTCONFIG_WORK_DIR}/mlm-supportconfig-#{namespace}-all-*.tar.gz", check_errors: false)
  bundle = out.strip
  raise ScriptError, "No supportconfig bundle (or more than one) in #{SUPPORTCONFIG_WORK_DIR} on #{host}" unless code.zero? && bundle.lines.size == 1

  [node, bundle]
end

# Generates the bundle of the host's namespace in a directory of its own.
#
# @param host [String] The RKE2 host, 'server' or 'proxy'.
def generate_supportconfig(host)
  node = get_target(host)
  namespace = Shellwords.escape(supportconfig_namespace(host))
  node.run_local("rm -rf #{SUPPORTCONFIG_WORK_DIR} #{SUPPORTCONFIG_TMP_DIR} && mkdir -p #{SUPPORTCONFIG_WORK_DIR} #{SUPPORTCONFIG_TMP_DIR}")
  command = "cd #{SUPPORTCONFIG_WORK_DIR} && PATH=#{SUPPORTCONFIG_DIR}:$PATH TMPDIR=#{SUPPORTCONFIG_TMP_DIR} kubectl mlm-supportconfig #{namespace}"
  # The plugin exits 0 when it produced a bundle, even a partial one: the bundle is checked by its own step.
  out, code = node.run_local(command, timeout: 5000, check_errors: false)
  raise ScriptError, "kubectl mlm-supportconfig exited with #{code} on #{host}: #{out.lines.last(20).join}" unless code.zero?

  supportconfig_bundle(host)
end

# Reads the SUMMARY.txt of a bundle, which is at the top of its only directory.
#
# @param node [RemoteNode] The RKE2 host.
# @param bundle [String] The path of the bundle on the host.
# @return [Array(String, Hash)] The directory of the bundle in the archive and the status of each label.
def read_supportconfig_summary(node, bundle)
  entry, code = node.run_local("tar tzf #{bundle} | grep -m1 -E '^[^/]+/SUMMARY[.]txt$'", check_errors: false)
  raise ScriptError, "SUMMARY.txt is not in the bundle #{bundle}" unless code.zero? && !entry.strip.empty?

  summary, = node.run_local("tar xzOf #{bundle} #{Shellwords.escape(entry.strip)}")
  results = {}
  summary.lines.each do |line|
    match = line.match(/^(\S+):\s+(.+)$/)
    results[match[1]] = match[2].strip if match
  end
  raise ScriptError, "The SUMMARY.txt of #{bundle} has no result line: #{summary}" if results.empty?

  [entry.strip.split('/').first, results]
end

# Returns the pods that the parts of a bundle name.
#
# @param parts [Hash] The status of each label.
# @return [Array<String>] The pods.
def supportconfig_pods(parts)
  parts.keys.filter_map { |label| label[/\A(?:logs|describe|spec):(.+)\z/, 1] }.uniq
end

# Fails when a part of the bundle is missing, or a part that must be there is not OK.
#
# @param parts [Hash] The status of each label, without the node collector.
def check_supportconfig_parts(parts)
  broken = parts.select do |label, status|
    status.match?(SUPPORTCONFIG_MISSING_PART) ||
      (label.start_with?('containers:') && status.start_with?('NONE')) ||
      (label == 'namespace' && status.start_with?('EMPTY'))
  end
  raise ScriptError, "Parts of the bundle that did not complete: #{broken}" unless broken.empty?

  pods = supportconfig_pods(parts)
  raise ScriptError, "The bundle has no pod: #{parts}" if pods.empty?

  required = %w[namespace-objects:core namespace-objects:secrets]
  required += pods.flat_map { |pod| ["logs:#{pod}", "describe:#{pod}", "spec:#{pod}"] }
  absent = required.reject { |label| parts[label].to_s.start_with?('OK') }
  raise ScriptError, "Parts of the bundle that are not OK: #{absent}" unless absent.empty?
end

# Fails when a file of the OK parts is missing, or the directory of an OK supportconfig has no file.
# The archive is not unpacked: its listing is a file of the work directory.
#
# @param node [RemoteNode] The RKE2 host.
# @param listing [String] The path of the archive's listing on the host.
# @param root [String] The directory of the bundle in the archive.
# @param parts [Hash] The status of each label, without the node collector.
def check_supportconfig_files(node, listing, root, parts)
  wanted = %w[SUMMARY.txt namespace/core.yaml namespace/secrets.yaml]
  wanted += supportconfig_pods(parts).flat_map { |pod| %w[logs.txt describe.txt pod.yaml].map { |name| "pods/#{pod}/#{name}" } }
  missing = wanted.reject { |path| node.run_local("grep -cxF -- #{Shellwords.escape("#{root}/#{path}")} #{listing}", check_errors: false).first.strip.to_i.positive? }
  raise ScriptError, "Files missing from the bundle: #{missing}" unless missing.empty?

  parts.each do |label, status|
    next unless label.start_with?('supportconfig:') && status.start_with?('OK')

    pod, container = label.delete_prefix('supportconfig:').split('/', 2)
    directory = "#{root}/pods/#{pod}/supportconfig-#{container}/"
    out, = node.run_local("grep -F -- #{Shellwords.escape(directory)} #{listing} | grep -vc '/$'", check_errors: false)
    raise ScriptError, "The supportconfig of #{pod}/#{container} is OK but its directory has no file in the bundle" unless out.strip.to_i.positive?
  end
end

# Checks that the bundle of the host has every part but the node collector.
# The archive's listing is removed on every path.
#
# @param host [String] The RKE2 host, 'server' or 'proxy'.
def check_supportconfig_bundle(host)
  node, bundle = supportconfig_bundle(host)
  listing = "#{SUPPORTCONFIG_WORK_DIR}/contents.txt"
  begin
    _out, code = node.run_local("tar tzf #{bundle} > #{listing}", check_errors: false)
    raise ScriptError, "The bundle #{bundle} on #{host} cannot be listed by tar" unless code.zero?

    root, results = read_supportconfig_summary(node, bundle)
    parts = results.reject { |label, _| label.start_with?('rancher-collector') }
    check_supportconfig_parts(parts)
    check_supportconfig_files(node, listing, root, parts)
  ensure
    node.run_local("rm -f #{listing}", check_errors: false)
  end
end

# Fails when no container of the bundle produced a supportconfig.
#
# @param host [String] The RKE2 host, 'server' or 'proxy'.
def check_supportconfig_produced(host)
  node, bundle = supportconfig_bundle(host)
  _root, results = read_supportconfig_summary(node, bundle)
  done = results.select { |label, status| label.start_with?('supportconfig:') && status.start_with?('OK') }
  raise ScriptError, "No container produced a supportconfig on #{host}: #{results}" if done.empty?
end

# Removes the plugin, its bundles and its temporary directory from the host.
#
# @param host [String] The RKE2 host, 'server' or 'proxy'.
def remove_supportconfig(host)
  get_target(host).run_local("rm -rf #{SUPPORTCONFIG_DIR}", check_errors: false)
end

# Fails when the plugin directory is still on the host.
#
# @param host [String] The RKE2 host, 'server' or 'proxy'.
def check_supportconfig_removed(host)
  _out, code = get_target(host).run_local("test ! -e #{SUPPORTCONFIG_DIR}", check_errors: false)
  raise ScriptError, "#{SUPPORTCONFIG_DIR} is still on #{host}" unless code.zero?
end
