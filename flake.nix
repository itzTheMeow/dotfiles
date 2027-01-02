rec {
  description = "My nixos config";

  inputs = {
    #TODO: go back to stable once it has this commit
    nixpkgs.url = "github:nixos/nixpkgs/7706dbc4e987f17b37351d01440bb88560430391";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    home-manager = {
      url = "github:itzTheMeow/home-manager/pegasus-frontend";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs = {
        nixpkgs.follows = "";
        home-manager.follows = "";
      };
    };
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    pedantix = {
      url = "github:Swarsel/pedantix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # required for ksmcon despite nixpkgs having a module
    bootvine = {
      url = "git+https://codeberg.org/wvhulle/bootvine";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # old nixpkgs versions for legacy software
    nixpkgs-bind916.url = "github:nixos/nixpkgs/4cfcbac24a1e0e57a6a5af28e12438137b93214c";
    nixpkgs-2605.url = "github:nixos/nixpkgs/nixos-26.05";

    catppuccin = {
      url = "github:catppuccin/nix/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    copyparty = {
      url = "github:9001/copyparty";
      inputs.flake-utils.follows = "flake-utils";
    };
    dns = {
      url = "github:nix-community/dns.nix";
      inputs = {
        flake-utils.follows = "flake-utils";
        nixpkgs.follows = "nixpkgs";
      };
    };
    plasma-manager = {
      url = "github:itzTheMeow/plasma-manager";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };
    degoog = {
      url = "github:degoog-org/degoog";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-vscode-extensions.url = "github:nix-community/nix-vscode-extensions";
    nypkgs = {
      url = "github:yunfachi/nypkgs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    vscode-server-fix.url = "github:nix-community/nixos-vscode-server";

    # my stuff
    ios-apt.url = "git+https://forge.xela.codes/xela/ios-apt.git";
    timefinder-electron = {
      url = "git+https://forge.xela.codes/xela/timefinder-electron.git";
      inputs = {
        flake-utils.follows = "flake-utils";
        nixpkgs.follows = "nixpkgs";
      };
    };

    # external nvstly repo that we read config from
    nvstly = {
      url = "git+ssh://nvstly-dotfiles/nvstly/dotfiles.git";
      flake = false;
    };
  };

  # this HAS to be static for the flake, so its the source of truth for the atticd config
  nixConfig = {
    extra-substituters = [ "https://attic.xela.codes/xela-master" ];
    extra-trusted-public-keys = [ "xela-master:Ul5iGYi/rWkh/IOZTxGvRi7AjiGAvCbYs68mcm3Al1w=" ];
  };

  outputs =
    { self, ... }@inputs:
    let
      nvstlyApps = import (inputs.nvstly + "/apps.nix");
      nvstlyHosts = import (inputs.nvstly + "/hosts.nix");
    in
    {
      # shared factory for other repos to consume
      lib.mkEntrypoint = import ./entrypoint.nix;

      # re-exports for other repos
      flakeInputs = inputs;
      hostsTable = import ./xelib/hosts.nix;
    }
    # actual dotfiles config
    // (import ./entrypoint.nix {
      inherit inputs nixConfig self;
      nixosDir = ./nixos;
      hosts = (import ./xelib/hosts.nix).hosts // nvstlyHosts.hosts;
      trustedHosts = (import ./xelib/hosts.nix).trustedHosts;
      externalHosts = nvstlyHosts.hosts;
      externalApps = nvstlyApps.hosts;
      externalRecords = nvstlyApps.extraRecords or [ ];
    });
}
