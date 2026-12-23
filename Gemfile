source "https://rubygems.org"

# Single source of truth for both builds: Cloudflare Pages runs `bundle install`
# against this, and devenv.nix builds the same Gemfile.lock through bundlerEnv.
# After changing anything here, run `update-gems` in the devenv shell to refresh
# Gemfile.lock and gemset.nix together.
#
# Deliberately NOT the `github-pages` gem: it pins Jekyll 3.x and activates a
# whole suite of plugins this site doesn't use.
gem "jekyll", "4.4.1"
gem "minima", "2.5.2"

# Only needed for `jekyll serve`.
gem "webrick", "~> 1.9"

# No longer bundled with Ruby since 3.4, but still required by liquid 4.
gem "bigdecimal", "~> 4.0"

group :jekyll_plugins do
  gem "jekyll-paginate", "1.1.0"
  gem "jekyll-redirect-from", "0.17.0"
  gem "jekyll-seo-tag", "2.9.1"
  gem "jekyll-sitemap", "1.4.0"
end
