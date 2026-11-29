package lab.weyland.golden;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import lab.weyland.golden.shared.InMemoryItemStore;
import lab.weyland.golden.shared.ItemStore;
import org.junit.jupiter.api.Test;
import org.springframework.boot.builder.SpringApplicationBuilder;
import org.springframework.boot.web.servlet.context.ServletWebServerApplicationContext;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

/** C8: on shutdown (SIGTERM closes the context) an in-flight request finishes before the store closes. */
class DrainTest {
    static final CountDownLatch IN_HANDLER = new CountDownLatch(1);
    static final CountDownLatch RELEASE = new CountDownLatch(1);
    static final InMemoryItemStore STORE = new InMemoryItemStore();

    /** Test-only: given to the application explicitly as a source. */
    @RestController
    static class Slow {
        @GetMapping("/slow")
        String slow() throws InterruptedException {
            IN_HANDLER.countDown();
            RELEASE.await(10, TimeUnit.SECONDS);
            return "done";
        }
    }

    static class Wiring {
        @Bean
        @Primary
        ItemStore drainStore() {
            return STORE;
        }
    }

    @Test
    void shutdownDrainsAnInFlightRequestBeforeTheStoreCloses() throws Exception {
        var ctx = (ServletWebServerApplicationContext) new SpringApplicationBuilder(App.class, Wiring.class, Slow.class)
                .properties("server.port=0").run();
        int port = ctx.getWebServer().getPort();
        CompletableFuture<HttpResponse<String>> inFlight = HttpClient.newHttpClient().sendAsync(
                HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + "/slow")).build(), HttpResponse.BodyHandlers.ofString());
        if (!IN_HANDLER.await(10, TimeUnit.SECONDS)) {
            HttpResponse<String> early = inFlight.getNow(null);
            throw new AssertionError("the request never reached the handler; it returned "
                    + (early == null ? "nothing" : early.statusCode() + " " + early.body()));
        }
        CompletableFuture<Void> closing = CompletableFuture.runAsync(ctx::close);
        Thread.sleep(200);
        assertTrue(!STORE.isClosed(), "the store stays open while a request is in flight");
        RELEASE.countDown();
        HttpResponse<String> res = inFlight.get(10, TimeUnit.SECONDS);
        assertEquals(200, res.statusCode());
        assertEquals("done", res.body());
        closing.get(30, TimeUnit.SECONDS);
        assertTrue(STORE.isClosed(), "the store closes once the server has drained");
    }
}
