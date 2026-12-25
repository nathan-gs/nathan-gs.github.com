{ pkgs, lib, config, inputs, ... }:

let
  # Keep in step with .ruby-version, which is what Cloudflare Pages uses.
  ruby = pkgs.ruby_3_4;

  # The gems from Gemfile.lock, so a local build runs exactly the versions
  # Cloudflare Pages installs. gemset.nix is generated from Gemfile.lock: run
  # `update-gems` rather than editing either by hand.
  gems = pkgs.bundlerEnv {
    name = "nathan-gs-gems";
    inherit ruby;
    gemdir = ./.;
    gemConfig = pkgs.defaultGemConfig // {
      # sass-embedded writes cli.rb into a directory it no longer creates. Newer
      # nixpkgs carries this same fix; drop it once devenv.lock has moved past it.
      sass-embedded = attrs:
        let base = pkgs.defaultGemConfig.sass-embedded attrs;
        in base // {
          postPatch = base.postPatch + ''
            sed -i "/^file File.absolute_path('cli.rb', ARCHDIR)/a\\  mkdir_p ARCHDIR" ext/sass/Rakefile
          '';
        };
    };
  };
in
{

  # https://devenv.sh/packages/
  packages = [
    pkgs.git
    gems
  ];

  languages.python.enable = true;
  languages.python.package = pkgs.python3.withPackages (ps: with ps; [
    requests
  ]);

  # https://devenv.sh/languages/
  # languages.rust.enable = true;

  # https://devenv.sh/processes/
  # processes.cargo-watch.exec = "cargo-watch";

  # https://devenv.sh/services/
  # services.postgres.enable = true;

  # https://devenv.sh/scripts/
  scripts.watch.exec = ''
    jekyll serve --host 0.0.0.0 --port 4001
  '';

  scripts.watch-incremental.exec = ''
    jekyll serve --host 0.0.0.0 --incremental --port 4001
  '';

  scripts.build-prod.exec = ''    
    JEKYLL_ENV=production jekyll build --strict_front_matter --destination ../nathan.gs-website-raw
    cd ../nathan.gs-website-raw
    git add -A
    git commit -a -m "$(date "+%Y-%m-%d %H:%M")"
  '';

  # Update every gem as far as the Gemfile allows, then regenerate gemset.nix.
  scripts.update-gems.exec = ''
    cd $DEVENV_ROOT
    BUNDLE_FORCE_RUBY_PLATFORM=true ${ruby}/bin/bundle lock --update
    ${pkgs.bundix}/bin/bundix --lockfile=Gemfile.lock --gemset=gemset.nix
  '';

  scripts.publish-prod.exec = ''
    cd ../nathan.gs-website-raw
    git push
  '';

  scripts.ha-map-card-gallery.exec = ''
    cd $DEVENV_ROOT
    rm -rf _tmp_ha_map_card
    git clone git@github.com:nathan-gs/ha-map-card.git _tmp_ha_map_card
    #cp -r /home/nathan/projects/ha-map-card _tmp_ha_map_card
    cd _tmp_ha_map_card/showcase
    for i in *; do
      if [ "$i" = "README.md" ]; then
        continue
      fi
      echo "Creating post for $i"
      mkdir -p $DEVENV_ROOT/ha-map-card/$i
      cp -r $i/README.md $DEVENV_ROOT/_ha_map_card/$i.md
      find "$i" -maxdepth 1 -type f ! -name "README.md" -exec cp -r {} "$DEVENV_ROOT/ha-map-card/$i/" \;
    done
    cd $DEVENV_ROOT
    rm -rf _tmp_ha_map_card
  '';

  # Copies the documentation of ha-map-card (its docs/ folder) into the
  # ha_map_card_docs collection, which is published under /docs/ha-map-card/.
  # Takes the main branch, or a local checkout when given its path.
  scripts.ha-map-card-docs.exec = ''
    cd $DEVENV_ROOT
    rm -rf _tmp_ha_map_card
    if [ -n "$1" ]; then
      src="$1"
    else
      git clone --depth 1 git@github.com:nathan-gs/ha-map-card.git _tmp_ha_map_card
      src=_tmp_ha_map_card
    fi

    rm -rf _ha_map_card_docs docs/ha-map-card/images
    mkdir -p _ha_map_card_docs docs/ha-map-card/images
    cp "$src"/docs/images/* docs/ha-map-card/images/

    for i in "$src"/docs/*.md; do
      echo "Creating docs page for $i"
      # The pages link to each other as relative .md files, which is what works
      # on GitHub. Here every page is a folder, so point the links at the
      # published URLs instead.
      #
      # They also show Home Assistant templates such as {{ states('...') }},
      # which are not Liquid: keep everything after the front matter raw.
      sed -E \
        -e 's|\]\(index\.md(#[^)]*)?\)|](/docs/ha-map-card/\1)|g' \
        -e 's|\]\(([a-z0-9-]+)\.md(#[^)]*)?\)|](/docs/ha-map-card/\1/\2)|g' \
        -e 's|\]\(images/|](/docs/ha-map-card/images/|g' \
        "$i" \
        | awk '{ print } /^---$/ && ++delimiters == 2 { print "{% raw %}" } END { print "{% endraw %}" }' \
        > _ha_map_card_docs/$(basename "$i")
    done

    # The overview is the landing page of the section.
    sed -i '0,/^---$/s||---\npermalink: /docs/ha-map-card/|' _ha_map_card_docs/index.md

    rm -rf _tmp_ha_map_card
  '';

  enterShell = ''
    git --version
  '';

  enterTest = ''
    echo "Running tests"
    git --version | grep --color=auto "${pkgs.git.version}"
  '';

}
