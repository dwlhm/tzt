{
  description = "tzt: a text editor for the terminal";

  # term owns the toolchain and the text libraries; tzt pins one commit of it and copies neither.
  inputs.term.url = "git+file:///Users/dwlhm/project/term?rev=a44ff9f57ff0d8637f335051db0a20fb132167e6";
  inputs.nixpkgs.follows = "term/nixpkgs";

  outputs = { self, term, nixpkgs }:
    let
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};
    in {
      devShells.${system}.default = term.devShells.${system}.default.overrideAttrs (old: {
        nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [
          pkgs.nodejs_22
          pkgs.pnpm
          pkgs.ripgrep # the tests of :grep and :find run the real rg
        ];
        TERM_PACKAGES = "${term}/packages";
        TZT_DEVSHELL = "1";
      });
    };
}
