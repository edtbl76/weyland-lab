defmodule GoldenPlug.ItemInput do
  @moduledoc """
  C2 (B267): the body's rules (name 1-64 characters, at most 5 tags, each a string) as a schemaless Ecto changeset,
  Plug's idiom (no schema module, no database); every failing field is named in the 422.
  """
  import Ecto.Changeset

  @types %{name: :string, tags: {:array, :string}}

  def validate!(params) do
    changeset =
      {%{tags: []}, @types}
      |> cast(params, Map.keys(@types))
      |> validate_required([:name])
      |> validate_length(:name, min: 1, max: 64)
      |> validate_length(:tags, max: 5)

    case apply_action(changeset, :insert) do
      {:ok, input} -> input
      {:error, invalid} -> raise Golden.ApiError.invalid(Golden.Http.changeset_fields(invalid))
    end
  end
end
