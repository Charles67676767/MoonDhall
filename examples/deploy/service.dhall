\(environment : Text) -> \(replicas : Natural) -> \(debug : Bool) ->
  { environment = environment
  , host = "${environment}.example.org"
  , replicas = replicas
  , debug = debug
  }
