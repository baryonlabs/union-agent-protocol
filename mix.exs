defmodule Uapg.MixProject do
  use Mix.Project

  @version "0.2.0"
  @source_url "https://github.com/baryonlabs/union-agent-protocol"

  def project do
    [
      app: :uapg,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      description:
        "Union Agent Protocol Gateway: discovery and translation across agent protocols (MCP, A2A, AG-UI, ...).",
      source_url: @source_url,
      package: [licenses: ["Apache-2.0"], links: %{"GitHub" => @source_url}]
    ]
  end

  # Runtime uses OTP only (:inets/:httpc, :ssl), so a host such as llm-os,
  # whose image cannot load extra NIFs, can take this as a plain mix dep.
  def application do
    [
      extra_applications: [:logger, :inets, :ssl, :public_key, :crypto],
      mod: {Uapg.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Optional: Plug serves the mobile JSON-RPC endpoint (Uapg.Mobile.Plug) and
  # Bandit runs it standalone; tests also use them for stub servers. Hosts
  # that only need discovery and translation (llm-os) can leave both out.
  defp deps do
    [
      {:bandit, "~> 1.6", optional: true},
      {:plug, "~> 1.16", optional: true}
    ]
  end
end
