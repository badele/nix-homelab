{
  lib,
  pkgs,
  pkgs-master,
  ...
}:
{
  imports = [ ../../modules/pkgs-master.nix ];

  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "charles"
      "burpsuite"
    ];

  home.packages = with pkgs; [
    # Tools
    sipcalc # IP subnetcalculator

    # Networking
    # [conflit] pietrasanta-traceroute # Traceroute utility
    # [conflit] tshark # Network protocol analyzer
    conntrack-tools # Connection tracking userspace tools
    iperf # Tool to measure IP bandwidth using UDP or TCP
    iputils # arping, clockdif, ping, tracepath
    mtr # Network diagnostics tool
    netcat-gnu # Utility which reads and writes data across network
    nmap # Network exploration tool and security scanner
    tcpdump # Network packet analyzer
    termshark # Terminal UI for tshark
    trippy # mtr traceroute alternative
    wireshark # Network protocol analyzer

    # Proxy
    pkgs-master.mitmproxy
    charles # Web debugging proxy application
    requestly # mockup and API tool

    # Security
    burpsuite # Web vulnerability scanner
    nikto # Web server scanner
  ];
}
