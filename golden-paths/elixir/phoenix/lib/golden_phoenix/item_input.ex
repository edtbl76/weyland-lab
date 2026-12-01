defmodule GoldenPhoenix.ItemInput do
  @moduledoc """
  C2 (B267): the body's rules (name 1-64 characters, at most 5 tags, each a string) as an Ecto embedded schema and
  its changeset, Phoenix's idiom (no database); every failing field is named in the 422.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field(:name, :string)
    field(:tags, {:array, :string}, default: [])
  end

  def changeset(params) do
    %__MODULE__{}
    |> cast(params, [:name, :tags])
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 64)
    |> validate_length(:tags, max: 5)
  end

  def validate(params) do
    case apply_action(changeset(params), :insert) do
      {:ok, input} -> {:ok, input}
      {:error, invalid} -> {:error, Golden.ApiError.invalid(Golden.Http.changeset_fields(invalid))}
    end
  end
end
