# Copyright (c) 2026 SUSE LLC
# SPDX-License-Identifier: MIT

@rke2
@no_user_creation
Feature: Supportconfig of the MLM server on RKE2
  In order to diagnose the MLM server running on RKE2
  As the system administrator
  I want to generate a support bundle with the kubectl plugin

  Scenario: Generate the support bundle of the server namespace
    Given The Kubernetes cluster is ready on "server"
    When I install the supportconfig kubectl plugin on "server"
    And I generate a supportconfig of the namespace of "server" with the kubectl plugin
    Then the supportconfig bundle of "server" should have every part except the node collector
    And at least one container of the supportconfig bundle of "server" should have produced a supportconfig

  Scenario: Cleanup: remove the supportconfig plugin and bundles from the server
    When I remove the supportconfig kubectl plugin and its bundles from "server"
    Then the supportconfig kubectl plugin and its bundles should be gone from "server"
