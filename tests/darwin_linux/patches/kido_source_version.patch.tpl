Match the CLI version to go.mod after rules_kido sets its release version.

diff --git a/cmd/kido/BUILD.bazel b/cmd/kido/BUILD.bazel
--- a/cmd/kido/BUILD.bazel
+++ b/cmd/kido/BUILD.bazel
@@ -88 +88 @@
-    x_defs = {"main.version": "0.6.0"},
+    x_defs = {"main.version": "{KIDO_VERSION}"},
