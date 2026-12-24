{
  description = "term: pinned toolchain and apps for building, testing and session automation";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "x86_64-darwin" "aarch64-linux" "x86_64-linux" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # nixpkgs' Odin ships vendor:wgpu without the prebuilt static library it links. Add the
      # official release named by vendor/wgpu/wgpu.odin. Odin resolves #directory through
      # symlinks, so vendor/wgpu is a real copy; the rest of the tree stays symlinked.
      odinRoot = pkgs:
        let
          wgpuNative = pkgs.fetchurl {
            url = "https://github.com/gfx-rs/wgpu-native/releases/download/v29.0.1.1/wgpu-macos-aarch64-release.zip";
            sha256 = "a5797a37b1adf720bcd5dcffb291edbbd5b7b14be0a3874c28e6393a655a7a3e";
          };
        in
        pkgs.runCommand "odin-root-${pkgs.odin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
          cp -rs ${pkgs.odin}/share $out
          chmod -R u+w $out
          rm -r $out/vendor/wgpu
          cp -r ${pkgs.odin}/share/vendor/wgpu $out/vendor/wgpu
          chmod -R u+w $out/vendor/wgpu
          lib=$out/vendor/wgpu/lib/wgpu-macos-aarch64-release/lib
          mkdir -p $lib
          unzip -j ${wgpuNative} lib/libwgpu_native.a -d $lib
        '';

      # compiler-rt 21's AddressSanitizer deadlocks at start-up on macOS 27 (AsanInitInternal ->
      # get_dyld_hdr -> dyld_shared_cache_iterate_text_swift -> _Block_copy -> malloc), so every
      # `odin ... -sanitize:address` binary hangs. Odin links through the clang first on its PATH:
      # put clang 22 (compiler-rt 22, which starts) ahead of the 21 that nixpkgs' wrapper adds.
      # Codegen stays on Odin's LLVM 21; the 22 runtime takes its instrumentation.
      #
      # AppKit draws a window in the style of the SDK its binary was linked with: macOS 26 and
      # later give the Liquid Glass traffic lights only from SDK 26 on, and the wrapper's default
      # is 14.4. The wrapper reads only the DEVELOPER_DIR that carries its target suffix, and
      # derives SDKROOT from it. The oldest macOS stays -minimum-os-version.
      linkClang = pkgs: pkgs.runCommand "clang-22-sdk-${pkgs.apple-sdk_26.version}" { nativeBuildInputs = [ pkgs.makeWrapper ]; } ''
        mkdir -p $out/bin
        makeWrapper ${pkgs.llvmPackages_22.clang}/bin/clang $out/bin/clang \
          --set DEVELOPER_DIR_${pkgs.llvmPackages_22.clang.suffixSalt} ${pkgs.apple-sdk_26}
      '';
      odinAsan = pkgs: pkgs.runCommand "odin-${pkgs.odin.version}-asan-clang22" { nativeBuildInputs = [ pkgs.makeWrapper ]; } ''
        mkdir -p $out/bin
        makeWrapper ${pkgs.odin}/bin/.odin-wrapped $out/bin/odin --argv0 odin \
          --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.llvmPackages_21.bintools pkgs.llvmPackages_21.llvm pkgs.llvmPackages_21.lld ]} \
          --prefix PATH : ${linkClang pkgs}/bin \
          --set-default ODIN_ROOT ${pkgs.odin}/share
      '';

      # Build, test and bundle Term on Apple silicon. NoCC: Odin links with linkClang.
      buildShell = pkgs: pkgs.mkShellNoCC {
        # fzf, tmux: term-contrib's tests (make test-contrib); z3, tlaplus: make formal;
        # rustc, cargo, clippy, rustfmt: termbridge (bridge/, a Cargo workspace).
        packages = with pkgs; [ (odinAsan pkgs) ols python3 z3 tlaplus fzf tmux rustc cargo clippy rustfmt ];
        ODIN_ROOT = "${odinRoot pkgs}";
        LIBRARY_PATH = pkgs.lib.makeLibraryPath (with pkgs; [ sdl3 freetype harfbuzz ]);
        TERM_DEVSHELL = "1";
      };
    in {
      devShells = forAll (pkgs: {
        # Real-app matrix for `term auto` real runs and golden snapshots
        # (docs: ~/brain/projects/term.md "Session automation"). Pinned by flake.lock
        # so recorded snapshots match the app versions that produced them.
        automation = pkgs.mkShell {
          packages = with pkgs; [
            fzf lazygit yazi btop htop
            vim neovim nano less
            dialog gum
            sqlite ruby bun
            eza git
            (python3.withPackages (ps: [ ps.textual ]))
          ];
        };
      } // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "aarch64-darwin") {
        default = buildShell pkgs;
      });
    };
}
