# Copyright (c) 2026 SUSE LLC
# SPDX-License-Identifier: MIT

@rke2
@no_user_creation
Feature: Supportconfig of the MLM proxy on RKE2
  In order to diagnose the MLM proxy running on RKE2
  As the system administrator
  I want to generate a support bundle with the kubectl plugin

  Scenario: Generate the support bundle of the proxy namespace
    Given The Kubernetes cluster is ready on "proxy"
    When I install the supportconfig kubectl plugin on "proxy"
    And I generate a supportconfig of the namespace of "proxy" with the kubectl plugin
    Then the supportconfig bundle of "proxy" should have every part except the node collector

  Scenario: Cleanup: remove the supportconfig plugin and bundles from the proxy
    When I remove the supportconfig kubectl plugin and its bundles from "proxy"
    Then the supportconfig kubectl plugin and its bundles should be gone from "proxy"
