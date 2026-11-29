package lab.weyland.golden;

import io.micronaut.core.annotation.Introspected;
import io.micronaut.core.annotation.Nullable;
import io.micronaut.http.HttpResponse;
import io.micronaut.http.annotation.Body;
import io.micronaut.http.annotation.Controller;
import io.micronaut.http.annotation.Get;
import io.micronaut.http.annotation.PathVariable;
import io.micronaut.http.annotation.Post;
import io.micronaut.http.annotation.QueryValue;
import io.micronaut.serde.annotation.Serdeable;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import lab.weyland.golden.shared.Item;
import lab.weyland.golden.shared.ItemStore;

/** C1 routing: the items resource, its inputs bound and validated by Micronaut (C2), the store injected (C7). */
@Controller("/items")
public class ItemsController {

    /** C2: the typed body, introspected at compile time for binding and validation. */
    @Serdeable
    @Introspected
    public record ItemIn(@NotNull @Size(min = 1, max = 64) String name, @Nullable @Size(max = 5) List<@NotNull String> tags) {
        public ItemIn {
            tags = tags == null ? List.of() : tags;
        }
    }

    private final ItemStore store;

    ItemsController(ItemStore store) {
        this.store = store;
    }

    @Get
    Map<String, Object> list(@QueryValue(defaultValue = "20") @Min(1) @Max(100) int limit,
                             @QueryValue(defaultValue = "0") @Min(0) int offset) {
        Map<String, Object> page = new LinkedHashMap<>();       // items, limit, offset: the order every path answers in
        page.put("items", store.list(limit, offset));
        page.put("limit", limit);
        page.put("offset", offset);
        return page;
    }

    @Get("/{id}")
    Item get(@PathVariable @Min(1) long id) {
        return store.get(id).orElseThrow(() -> new ApiError(404, "not_found", "item " + id + " not found"));
    }

    @Post
    HttpResponse<Item> create(@Valid @Body ItemIn body) {
        return HttpResponse.created(store.create(body.name(), body.tags()));
    }
}
