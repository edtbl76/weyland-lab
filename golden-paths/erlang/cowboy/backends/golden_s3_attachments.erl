%% An item's attachment in S3 (MinIO), keyed by item id (erlcloud). B267.
-module(golden_s3_attachments).
-include_lib("erlcloud/include/erlcloud_aws.hrl").
-export([new/5, ensure_bucket/1, put/3, get/2]).

new(Endpoint, Bucket, AccessKey, SecretKey, Region) ->
    {ok, _} = application:ensure_all_started(erlcloud),
    #{host := Host, port := Port} = golden_backends:url(Endpoint),
    Scheme = hd(string:split(Endpoint, "://")) ++ "://",
    Config0 = erlcloud_s3:new(AccessKey, SecretKey, Host, Port),
    Config = Config0#aws_config{s3_scheme = Scheme, s3_bucket_access_method = path, aws_region = Region},
    #{bucket => Bucket, config => Config}.

ensure_bucket(#{bucket := Bucket, config := Config}) ->
    Names = [proplists:get_value(name, B) || B <- proplists:get_value(buckets, erlcloud_s3:list_buckets(Config), [])],
    case lists:member(Bucket, Names) of
        true -> ok;
        false -> ok = erlcloud_s3:create_bucket(Bucket, Config)
    end.

put(#{bucket := Bucket, config := Config}, Id, Data) ->
    _ = erlcloud_s3:put_object(Bucket, "items/" ++ integer_to_list(Id), Data, Config),
    ok.

get(#{bucket := Bucket, config := Config}, Id) ->
    iolist_to_binary(proplists:get_value(content, erlcloud_s3:get_object(Bucket, "items/" ++ integer_to_list(Id), Config))).
