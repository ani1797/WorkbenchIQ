# Web front end (Next.js standalone). Build from the frontend/ directory:
#   az acr build -f frontend/Dockerfile frontend
# NEXT_PUBLIC_API_URL is baked at build time and is intentionally left empty: the browser calls
# relative /api/* routes, which the server-side proxy forwards to API_URL (set at run time).
FROM node:20-alpine AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci

FROM node:20-alpine AS build
WORKDIR /app
ARG COMMIT_SHA=unknown
ENV COMMIT_SHA=$COMMIT_SHA NEXT_TELEMETRY_DISABLED=1
COPY --from=deps /app/node_modules ./node_modules
COPY . .
RUN npm run build

FROM node:20-alpine AS run
WORKDIR /app
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 PORT=3000 HOSTNAME=0.0.0.0
COPY --from=build /app/.next/standalone ./
COPY --from=build /app/.next/static ./.next/static
EXPOSE 3000
CMD ["node", "server.js"]
