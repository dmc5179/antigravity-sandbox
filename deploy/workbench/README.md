# Antigravity RHOAI workbench

Create the namespace and make it visible in the OpenShift AI dashboard:

```bash
oc create namespace agy-workbench
oc label namespace agy-workbench opendatahub.io/dashboard=true
```

Create the optional Gemini API key Secret (omit this step to start without a
key):

```bash
oc -n agy-workbench create secret generic gemini-api-key \
  --from-literal=GEMINI_API_KEY="$GEMINI_API_KEY"
```

Deploy the PVC, generated settings ConfigMap, and Notebook:

```bash
oc apply -k deploy/workbench/
```

Open the OpenShift AI dashboard route and select the `agy` workbench, or append
the workbench path to the dashboard host:

```bash
DASHBOARD_HOST=$(oc -n redhat-ods-applications get route rhods-dashboard \
  -o jsonpath='{.spec.host}')
echo "https://${DASHBOARD_HOST}/notebook/agy-workbench/agy"
```
