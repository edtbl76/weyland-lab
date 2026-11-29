package lab.weyland.golden;

import jakarta.validation.Valid;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import jakarta.ws.rs.Consumes;
import jakarta.ws.rs.DefaultValue;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.POST;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.PathParam;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.QueryParam;
import jakarta.ws.rs.core.MediaType;
import jakarta.ws.rs.core.Response;
import java.util.List;
import java.util.Map;
import lab.weyland.golden.shared.Item;
import lab.weyland.golden.shared.ItemStore;

/**
 * C1 routing: the items resource, its inputs validated by Hibernate Validator (C2), the store injected (C7).
 *
 * <p>The numeric parameters bind as validated Strings: JAX-RS turns a value it cannot convert (limit=x, /items/abc)
 * into a bare 404, which would hide the field; @Pattern + @Min/@Max (Hibernate Validator supports them on a String)
 * make it the contract's 422 naming the field.
 */
@Path("/items")
@Produces(MediaType.APPLICATION_JSON)
public class ItemsResource {
    private static final String INTEGER = "-?[0-9]{1,18}";
    private static final String MUST_BE_INTEGER = "must be an integer";

    /** C2: the typed body. */
    public record ItemIn(@NotNull @Size(min = 1, max = 64) String name, @Size(max = 5) List<@NotNull String> tags) {
        public ItemIn {
            tags = tags == null ? List.of() : tags;
        }
    }

    private final ItemStore store;

    ItemsResource(ItemStore store) {
        this.store = store;
    }

    @GET
    public Map<String, Object> list(
            @QueryParam("limit") @DefaultValue("20") @Pattern(regexp = INTEGER, message = MUST_BE_INTEGER) @Min(1) @Max(100) String limit,
            @QueryParam("offset") @DefaultValue("0") @Pattern(regexp = INTEGER, message = MUST_BE_INTEGER) @Min(0) String offset) {
        int l = Integer.parseInt(limit);
        int o = Integer.parseInt(offset);
        return Map.of("items", store.list(l, o), "limit", l, "offset", o);
    }

    @GET
    @Path("{id}")
    public Item get(@PathParam("id") @Pattern(regexp = INTEGER, message = MUST_BE_INTEGER) @Min(1) String id) {
        long key = Long.parseLong(id);
        return store.get(key).orElseThrow(() -> new ApiError(404, "not_found", "item " + key + " not found"));
    }

    @POST
    @Consumes(MediaType.APPLICATION_JSON)
    public Response create(@Valid @NotNull ItemIn body) {
        return Response.status(201).entity(store.create(body.name(), body.tags())).build();
    }
}
