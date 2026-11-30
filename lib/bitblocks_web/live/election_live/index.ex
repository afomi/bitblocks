defmodule BitblocksWeb.ElectionLive.Index do
  @moduledoc """
  `/elections`: the listed elections, newest date first, each named by its
  title and date ("PBA Board · 2026-12-15"), so an organization's elections
  read as a dated series (`Elections.listed/0`); and any election opened by
  the outpoint of its record. Bitblocks reads the chain and does not cast a
  vote.
  """
  use BitblocksWeb, :live_view

  alias Bitblocks.Elections
  alias BitblocksWeb.ElectionCount
  alias BitblocksWeb.Seo

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       Seo.public_page(
         page_title: "Elections",
         meta_description:
           "Elections recorded on Bitcoin SV, newest first, each with its live count. Bitblocks reads the chain and does not cast a vote.",
         canonical_path: "/elections"
       )
     )
     |> assign(:elections, Elections.listed())
     |> assign(:error, nil)}
  end

  @impl true
  def handle_event("open", params, socket) do
    outpoint = params |> Map.get("outpoint", "") |> String.trim()

    if outpoint == "" do
      {:noreply, assign(socket, :error, ElectionCount.message(:invalid_outpoint))}
    else
      {:noreply, push_navigate(socket, to: ~p"/elections/#{outpoint}")}
    end
  end
end
