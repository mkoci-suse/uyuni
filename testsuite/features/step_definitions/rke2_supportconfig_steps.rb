# Copyright (c) 2026 SUSE LLC.
# SPDX-License-Identifier: MIT

# Supportconfig of the RKE2 workloads with the kubectl plugin (SUSE/spacewalk#32104); the helpers are in support/supportconfig.rb.

When(/^I install the supportconfig kubectl plugin on "([^"]*)"$/) do |host|
  install_supportconfig_plugin(host)
end

When(/^I generate a supportconfig of the namespace of "([^"]*)" with the kubectl plugin$/) do |host|
  generate_supportconfig(host)
end

Then(/^the supportconfig bundle of "([^"]*)" should have every part except the node collector$/) do |host|
  check_supportconfig_bundle(host)
end

Then(/^at least one container of the supportconfig bundle of "([^"]*)" should have produced a supportconfig$/) do |host|
  check_supportconfig_produced(host)
end

When(/^I remove the supportconfig kubectl plugin and its bundles from "([^"]*)"$/) do |host|
  remove_supportconfig(host)
end

Then(/^the supportconfig kubectl plugin and its bundles should be gone from "([^"]*)"$/) do |host|
  check_supportconfig_removed(host)
end
