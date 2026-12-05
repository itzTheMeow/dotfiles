# swift/ios stuff
{
  pkgs,
  utils,
  ...
}:
{
  #? INIT: the Darwin SDK has to be downloaded from apple
  #? https://developer.apple.com/download/all/?q=Xcode
  #? xtool sdk install ~/Downloads/Xcode_27.1.xip
  environment.systemPackages = with pkgs; [
    swift
    swiftpm
  ];

  programs.xtool.enable = true;

  programs.vscode.extensions = with pkgs.vscode-stores; [
    nixpkgs.llvm-vs-code-extensions.lldb-dap # LLDB DAP
    openvsx.vknabel.vscode-swiftformat # SwiftFormat
    openvsx.swiftlang.swift-vscode # Swift
    marketplace.ivhernandez.vscode-plist # Property List Editor
  ];

  home-manager.importUser = [
    (utils.zedExtensions [ "swift" ])
    # global sourcekit-lsp config to use darwin sdk
    (hm: {
      home.file.".sourcekit-lsp/config.json".text = builtins.toJSON {
        swiftPM = {
          swiftSDKsDirectory = "${hm.config.home.homeDirectory}/.swiftpm/swift-sdks";
          swiftSDK = "darwin";
        };
      };
    })
  ];
}
