{
  description = "tzt: a text editor for the terminal";

  # term owns the toolchain and the text libraries; tzt pins one commit of it and copies neither.
  inputs.term.url = "git+file:///Users/dwlhm/project/term?rev=a44ff9f57ff0d8637f335051db0a20fb132167e6";

  outputs = { self, term }:
    let system = "aarch64-darwin"; in {
      devShells.${system}.default = term.devShells.${system}.default.overrideAttrs (_: {
        TERM_PACKAGES = "${term}/packages";
        TZT_DEVSHELL = "1";
      });
    };
}
