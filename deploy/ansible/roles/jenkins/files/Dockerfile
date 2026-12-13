# HC-15: Jenkins controller with the plugins baked in, configured by JCasC.
ARG JENKINS_IMAGE=jenkins/jenkins:lts-jdk21
FROM ${JENKINS_IMAGE}

# Owned by root: the jenkins user only reads the list
COPY plugins.txt /usr/share/jenkins/ref/plugins.txt
RUN jenkins-plugin-cli --plugin-file /usr/share/jenkins/ref/plugins.txt

# The base image already runs as jenkins (uid 1000); state it explicitly
USER 1000
