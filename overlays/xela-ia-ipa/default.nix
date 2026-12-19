final: prev: {
  xela-ia-ipa = final.callPackage (
    {
      lib,
      makeBinaryWrapper,
      python3,
      runCommand,
    }:
    let
      pythonEnv = python3.withPackages (ps: [ ps.internetarchive ]);
    in
    runCommand "xela-ia-ipa"
      {
        nativeBuildInputs = [ makeBinaryWrapper ];
        meta = {
          description = "Upload iOS .ipa files to archive.org with metadata parsed from the IPA";
          mainProgram = "xela-ia-ipa";
        };
      }
      ''
        install -Dm755 ${./xela-ia-ipa.py} $out/bin/xela-ia-ipa
        wrapProgram $out/bin/xela-ia-ipa \
          --prefix PATH : ${lib.makeBinPath [ pythonEnv ]}
      ''
  ) { };
}
