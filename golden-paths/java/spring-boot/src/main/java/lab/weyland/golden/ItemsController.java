package lab.weyland.golden;

import jakarta.validation.Valid;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import java.util.List;
import java.util.Map;
import lab.weyland.golden.shared.Item;
import lab.weyland.golden.shared.ItemStore;
import org.springframework.http.HttpStatus;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

/** C1 routing: the items resource, its inputs bound and validated by Spring (C2), the store injected (C7). */
@RestController
@Validated
public class ItemsController {

    /** C2: the typed body. Strict binding (application.properties): a number is not coerced into a tag string. */
    public record ItemIn(@NotNull @Size(min = 1, max = 64) String name, @Size(max = 5) List<@NotNull String> tags) {
        public ItemIn {
            tags = tags == null ? List.of() : tags;
        }
    }

    private final ItemStore store;

    ItemsController(ItemStore store) {
        this.store = store;
    }

    @GetMapping("/items")
    Map<String, Object> list(@RequestParam(defaultValue = "20") @Min(1) @Max(100) int limit,
                             @RequestParam(defaultValue = "0") @Min(0) int offset) {
        return Map.of("items", store.list(limit, offset), "limit", limit, "offset", offset);
    }

    @GetMapping("/items/{id}")
    Item get(@PathVariable @Min(1) long id) {
        return store.get(id).orElseThrow(() -> new ApiError(404, "not_found", "item " + id + " not found"));
    }

    @PostMapping("/items")
    @ResponseStatus(HttpStatus.CREATED)
    Item create(@Valid @RequestBody ItemIn body) {
        return store.create(body.name(), body.tags());
    }
}
