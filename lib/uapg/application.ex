defmodule Uapg.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [{Uapg.Discovery.Cache, name: Uapg.Discovery.Cache}]
    Supervisor.start_link(children, strategy: :one_for_one, name: Uapg.Supervisor)
  end
end
