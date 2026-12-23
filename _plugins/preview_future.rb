# frozen_string_literal: true

# Render future-dated posts outside production (e.g. local dev and Cloudflare
# Pages PR previews), while keeping future posts hidden in production builds.
enable_future = proc do |site|
  next if Jekyll.env == "production"

  site.future = true
  site.config["future"] = true
end

# :after_init runs right after plugins load on the first build; :after_reset
# covers subsequent watch/serve rebuilds.
Jekyll::Hooks.register :site, :after_init, &enable_future
Jekyll::Hooks.register :site, :after_reset, &enable_future
