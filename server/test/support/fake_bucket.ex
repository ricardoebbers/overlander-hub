defmodule Overlander.FakeBucket do
  @moduledoc """
  A minimal S3 bucket for tests, served by Bandit: HEAD, PUT and DELETE on
  `/<key>`, and ListObjectsV2 (`GET /?list-type=2`, one page with every key),
  objects kept in an Agent. It does not check signatures (the AWS test vectors
  in `Overlander.BackupTest` do); it refuses requests without one.
  """
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(objects), do: objects

  @impl true
  def call(conn, objects) do
    key = String.trim_leading(conn.request_path, "/")

    case {conn.method, get_req_header(conn, "authorization")} do
      {_method, []} ->
        send_resp(conn, 403, "unsigned")

      {"HEAD", _auth} ->
        status = if Agent.get(objects, &Map.has_key?(&1, key)), do: 200, else: 404
        send_resp(conn, status, "")

      {"PUT", _auth} ->
        {conn, body} = read_all(conn, [])
        Agent.update(objects, &Map.put(&1, key, body))
        send_resp(conn, 200, "")

      {"DELETE", _auth} ->
        Agent.update(objects, &Map.delete(&1, key))
        send_resp(conn, 204, "")

      {"GET", _auth} when key == "" and conn.query_string == "list-type=2" ->
        contents =
          for key <- objects |> Agent.get(&Map.keys/1) |> Enum.sort(),
              do: "<Contents><Key>#{Plug.HTML.html_escape(key)}</Key></Contents>"

        send_resp(
          conn,
          200,
          ~s(<?xml version="1.0" encoding="UTF-8"?><ListBucketResult><IsTruncated>false</IsTruncated>) <>
            Enum.join(contents) <> "</ListBucketResult>"
        )
    end
  end

  defp read_all(conn, acc) do
    case read_body(conn) do
      {:ok, data, conn} -> {conn, IO.iodata_to_binary([acc, data])}
      {:more, data, conn} -> read_all(conn, [acc, data])
    end
  end
end
