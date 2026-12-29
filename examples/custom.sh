#!/bin/sh
# Optional guest setup script for rex-microsandbox (`rex-host` mode).
# Copy to ~/.config/rex-microsandbox/custom.sh to run automatically in every new sandbox.
#
# Never put API keys or tokens in this file. Use Microsandbox's native host-boundary
# secret injection instead (`secrets = { "GITHUB_TOKEN@api.github.com,github.com" }`).

# Example: install git and ripgrep on Debian/Ubuntu images.
# apt-get update -qq && apt-get install -y -qq git ripgrep

# Example: install your dotfiles.
# git clone --depth 1 https://github.com/you/dotfiles "$HOME/.dotfiles" && "$HOME/.dotfiles/install.sh"
