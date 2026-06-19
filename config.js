// Configuración de runtime del frontend OFID.
//
// Este archivo se sirve junto al sitio estático y es leído por
// "Chat OFID.dc.html" a través de window.OFID_CONFIG. El script deploy.sh lo
// regenera en tiempo de despliegue con los identificadores correctos.
//
// No requiere recompilar nada: basta con sobrescribir este archivo y subirlo.
window.OFID_CONFIG = {
  // Endpoint WebSocket de API Gateway (stack de infraestructura, output
  // ofid-ws-endpoint). Vacío => MODO DEMO (eco simulado).
  wsEndpoint: "wss://gcwjbzbqcg.execute-api.us-east-1.amazonaws.com/socket/",
  // ARN del runtime de AgentCore a invocar (se envía en cada mensaje).
  agentcoreRuntimeArn: "arn:aws:bedrock-agentcore:us-east-1:402631154390:runtime/dpibancowagent_MyAgent-HNKeaXET21",
  // Modelo de inferencia (informativo; el agente usa Nova Pro por defecto).
  modelName: "amazon.nova-pro-v1:0",
  // true => el backend transmite la respuesta token a token (mejor UX).
  streaming: true,
};
